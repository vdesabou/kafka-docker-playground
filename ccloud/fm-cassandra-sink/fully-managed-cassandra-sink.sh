#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

NGROK_AUTH_TOKEN=${NGROK_AUTH_TOKEN:-$1}

display_ngrok_warning

bootstrap_ccloud_environment

docker compose build
docker compose down -v --remove-orphans
docker compose up -d --quiet-pull

function cqlsh () {
  playground container exec --container cassandra --command "cqlsh -u cassandra -p cassandra -e \"$1\""
}

log "Waiting for Cassandra to be ready..."
MAX_WAIT=180
CUR_WAIT=0
until cqlsh "SELECT now() FROM system.local;" > /dev/null 2>&1
do
  sleep 3
  CUR_WAIT=$(( CUR_WAIT+3 ))
  if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
  then
    logerror "❌ Cassandra did not become ready after $MAX_WAIT seconds"
    exit 1
  fi
done
log "✅ Cassandra is ready!"

log "Getting local datacenter name"
# the value is on the line after the ------ separator (cqlsh prints warnings and blank lines before the header)
DATACENTER=$(cqlsh "SELECT data_center FROM system.local;" | awk '/^-+/ { getline; gsub(/[ \r]/, ""); print; exit }')
if [ -z "$DATACENTER" ]
then
  logerror "❌ could not get the local datacenter name: loadBalancing.localDc must match it, otherwise the driver fails with NoNodeAvailableException"
  exit 1
fi
log "Local datacenter is $DATACENTER"

get_ngrok_url

set +e
playground topic delete --topic orders
sleep 3
set -e
playground topic create --topic orders --nb-partitions 1

log "Sending 10 orders to topic orders, Avro key and value: auto create table needs a schema for both, the key fields become the primary key"
playground topic produce -t orders --nb-messages 10 --key-format avro --value-format avro --key '
{
  "type": "record",
  "name": "order_key",
  "fields": [
    {
      "name": "id",
      "type": {
        "type": "int",
        "arg.properties": {
          "iteration": { "start": 1 }
        }
      }
    }
  ]
}
' << 'EOF'
{
  "type": "record",
  "name": "order",
  "fields": [
    {
      "name": "product",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["laptop", "phone", "tablet"]
        }
      }
    },
    {
      "name": "quantity",
      "type": {
        "type": "int",
        "arg.properties": {
          "range": { "min": 1, "max": 10 }
        }
      }
    },
    {
      "name": "price",
      "type": "double"
    }
  ]
}
EOF

connector_name="CassandraSink_$USER"
set +e
playground connector delete --connector $connector_name > /dev/null 2>&1
set -e

log "Creating fully managed connector: IMPLICIT mapping mode, keyspace and table created by the connector, table evolved on new fields"
playground connector create-or-update --connector $connector_name << EOF
{
  "connector.class": "CassandraSink",
  "name": "$connector_name",
  "kafka.auth.mode": "KAFKA_API_KEY",
  "kafka.api.key": "$CLOUD_KEY",
  "kafka.api.secret": "$CLOUD_SECRET",
  "topics": "orders",
  "input.key.format": "AVRO",
  "input.data.format": "AVRO",
  "deployment.type": "Apache Cassandra or DSE",
  "contactPoints": "$NGROK_HOSTNAME",
  "port": "$NGROK_PORT",
  "loadBalancing.localDc": "$DATACENTER",
  "auth.provider": "PLAIN",
  "auth.username": "cassandra",
  "auth.password": "cassandra",
  "mappingMode": "IMPLICIT",
  "keyspace": "ks",
  "createKeyspace": "true",
  "createTable": "true",
  "evolveTable": "true",
  "tasks.max": "1"
}
EOF
wait_for_ccloud_connector_up $connector_name 180

function wait_for_rows () {
  expected=$1
  MAX_WAIT=180
  CUR_WAIT=0
  log "⌛ Waiting up to $MAX_WAIT seconds for $expected rows in table ks.orders"
  until cqlsh "SELECT * FROM ks.orders;" > /tmp/result.log 2>&1 && grep -q "($expected rows)" /tmp/result.log
  do
    sleep 10
    CUR_WAIT=$(( CUR_WAIT+10 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
    then
      cat /tmp/result.log
      logerror "❌ table ks.orders does not contain $expected rows after $MAX_WAIT seconds"
      playground connector show-lag --connector $connector_name
      exit 1
    fi
  done
  cat /tmp/result.log
}

wait_for_rows 10

log "Table ks.orders created by the connector: the key field id is the primary key"
cqlsh "DESCRIBE TABLE ks.orders;" > /tmp/describe.log 2>&1
cat /tmp/describe.log
grep -i "id int PRIMARY KEY" /tmp/describe.log

log "Sending 1 order with a new field customer (default value, backward compatible): auto evolve table adds the column"
playground topic produce -t orders --nb-messages 1 --key-format avro --value-format avro --key '{"type":"record","name":"order_key","fields":[{"name":"id","type":"int"}]}' --forced-key '{"id":11}' --forced-value '{"product":"foo","quantity":1,"price":9.99,"customer":"alice"}' << 'EOF'
{
  "type": "record",
  "name": "order",
  "fields": [
    {
      "name": "product",
      "type": "string"
    },
    {
      "name": "quantity",
      "type": "int"
    },
    {
      "name": "price",
      "type": "double"
    },
    {
      "name": "customer",
      "type": "string",
      "default": "none"
    }
  ]
}
EOF

wait_for_rows 11
grep "alice" /tmp/result.log

log "Do you want to delete the fully managed connector $connector_name ?"
check_if_continue

playground connector delete --connector $connector_name

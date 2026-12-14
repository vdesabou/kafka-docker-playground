#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# a Standard cluster when the example creates one (CLUSTER_NAME not set). playground run exports CLUSTER_TYPE=basic
# when --cluster-type is not passed, so basic can't be told apart from the default: it is replaced by standard
if [ -z "$CLUSTER_NAME" ] && { [ -z "$CLUSTER_TYPE" ] || [ "$CLUSTER_TYPE" == "basic" ]; }
then
    logwarn "🔋 this example creates a Standard cluster, not a Basic one (CLUSTER_TYPE was ${CLUSTER_TYPE:-not set})"
    export CLUSTER_TYPE=standard
fi
bootstrap_ccloud_environment

if [ "$CLUSTER_CLOUD" != "aws" ]
then
    logwarn "⏭️ Lightning Tables are only available on AWS, the cluster is on $CLUSTER_CLOUD"
    exit 111
fi

# confluent rtce and confluent lightning: Confluent CLI 4.82.0 or later
check_confluent_version 4.82.0
# a failure of the command itself (not logged in, API error) is a failure, not a skip
if ! rtce_regions=$(confluent rtce region list --cloud aws -o json)
then
    logerror "❌ confluent rtce region list --cloud aws failed"
    exit 1
fi
if ! echo "$rtce_regions" | jq -e --arg r "$CLUSTER_REGION" '[.. | strings | select(. == $r)] | length > 0' > /dev/null
then
    logwarn "⏭️ Lightning Tables are not available in region $CLUSTER_REGION (see confluent rtce region list --cloud aws)"
    exit 111
fi

ENVIRONMENT=${ENVIRONMENT:-$(playground state get ccloud.ENVIRONMENT)}
CLUSTER_ID=$(confluent kafka cluster describe -o json | jq -r '.id')
TOPIC=lt_orders_upsert

# set LIGHTNING_KEEP_RESOURCES=1 to keep what the example created (Lightning Table, topic) for manual
# inspection and queries: they are billed until you delete them
function keep_resources_summary {
    logwarn "🧰 LIGHTNING_KEEP_RESOURCES is set: nothing is deleted, the Lightning Table is billed until you delete it"
    log "Lightning Table and topic $TOPIC (environment $ENVIRONMENT, cluster $CLUSTER_ID), query it with:"
    log "  confluent lightning query --sql \"SELECT * FROM $TOPIC LIMIT 10\" --environment $ENVIRONMENT --cluster $CLUSTER_ID"
    log "To delete them:"
    log "  confluent rtce rtce-topic delete $TOPIC --environment $ENVIRONMENT --cluster $CLUSTER_ID --force"
    log "  playground topic delete --topic $TOPIC"
}

function cleanup_cloud_resources {
    if [ -n "$LIGHTNING_KEEP_RESOURCES" ]
    then
        keep_resources_summary
        return
    fi
    set +e
    log "Disabling the Lightning Table of topic $TOPIC"
    confluent rtce rtce-topic delete "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --force
    playground topic delete --topic "$TOPIC"
    set -e
}
trap cleanup_cloud_resources EXIT

# a Lightning Table query, rows as a JSON array of objects (unquoted column names are in uppercase)
function lightning_query {
    confluent lightning query --sql "$1" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" -o json
}

# waits until a query returns the expected number of rows
function wait_for_rows {
    local sql="$1"
    local expected="$2"
    local nb_rows=0
    for i in $(seq 1 30)
    do
        nb_rows=$(lightning_query "$sql" 2> /dev/null | jq 'length' 2> /dev/null) || nb_rows=0
        [[ "$nb_rows" =~ ^[0-9]+$ ]] || nb_rows=0
        if [ "$nb_rows" -eq "$expected" ]
        then
            return 0
        fi
        sleep 10
    done
    logerror "❌ \"$sql\" returns $nb_rows rows after 5 minutes, expected $expected"
    lightning_query "$sql"
    exit 1
}

set +e
confluent rtce rtce-topic delete "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --force > /dev/null 2>&1
playground topic delete --topic "$TOPIC"
sleep 3
set -e
log "Creating topic $TOPIC with cleanup.policy=compact: the Lightning Table uses upsert mode, the record key is the primary key"
playground topic create --topic "$TOPIC" --nb-partitions 1 --config cleanup.policy=compact

# Avro key: ORDER_KEY, generated from start (one key per record, starting at start)
function order_key_schema {
    local start="$1"
    cat << KEYEOF
{
  "type": "record",
  "name": "order_key",
  "fields": [
    {
      "name": "ORDER_KEY",
      "type": {
        "type": "int",
        "arg.properties": {
          "iteration": { "start": $start }
        }
      }
    }
  ]
}
KEYEOF
}

log "Sending 10 orders with an Avro key (ORDER_KEY 1 to 10) and an Avro value"
playground topic produce -t "$TOPIC" --nb-messages 10 --key "$(order_key_schema 1)" --derive-key-schema-as AVRO --derive-value-schema-as AVRO << 'EOF'
{
  "type": "record",
  "name": "order",
  "fields": [
    {
      "name": "ORDER_ID",
      "type": {
        "type": "int",
        "arg.properties": {
          "iteration": { "start": 1 }
        }
      }
    },
    {
      "name": "PRODUCT",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["laptop", "phone", "tablet"]
        }
      }
    },
    {
      "name": "QUANTITY",
      "type": {
        "type": "int",
        "arg.properties": {
          "range": { "min": 1, "max": 10 }
        }
      }
    },
    {
      "name": "STATUS",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["pending", "shipped"]
        }
      }
    }
  ]
}
EOF

log "Enabling the Lightning Table of topic $TOPIC"
confluent rtce rtce-topic create --cloud aws --region "$CLUSTER_REGION" --topic-name "$TOPIC" \
    --description "Current state of customer orders: one row per order key, with ORDER_ID, PRODUCT, QUANTITY and STATUS" \
    --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --wait --timeout 30m
confluent rtce rtce-topic describe "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT"

log "Waiting for the Lightning Table to be ACTIVE in SHOW TABLES"
active=0
for i in $(seq 1 60)
do
    active=$(lightning_query "SHOW TABLES" 2> /dev/null | jq --arg t "$TOPIC" '[.[] | select(tostring | contains($t)) | select(tostring | contains("ACTIVE"))] | length' 2> /dev/null) || active=0
    [[ "$active" =~ ^[0-9]+$ ]] || active=0
    if [ "$active" -ge 1 ]
    then
        break
    fi
    sleep 10
done
lightning_query "SHOW TABLES" | jq .
if [ "$active" -lt 1 ]
then
    logerror "❌ the Lightning Table of topic $TOPIC is not ACTIVE after 10 minutes"
    exit 1
fi
log "✅ the Lightning Table of topic $TOPIC is ACTIVE"

log "Columns of the Lightning Table (the record key is the primary key)"
lightning_query "DESCRIBE $TOPIC" | jq .

wait_for_rows "SELECT ORDER_ID FROM $TOPIC" 10
log "✅ the Lightning Table has the 10 orders"

log "Updating ORDER_KEY 2 (QUANTITY 99, STATUS delivered): last write wins for a key"
# the value schema is the one --derive-value-schema-as registered for the 10 orders (record name "Schema"): another
# record name would be an incompatible schema change
playground topic produce -t "$TOPIC" --nb-messages 1 --key "$(order_key_schema 2)" --derive-key-schema-as AVRO --value-format avro --forced-value '{"ORDER_ID":2,"PRODUCT":"laptop","QUANTITY":99,"STATUS":"delivered"}' << 'EOF'
{
  "type": "record",
  "name": "Schema",
  "fields": [
    { "name": "ORDER_ID", "type": "int" },
    { "name": "PRODUCT", "type": "string" },
    { "name": "QUANTITY", "type": "int" },
    { "name": "STATUS", "type": "string" }
  ]
}
EOF

log "Deleting ORDER_KEY 5 with a tombstone (Avro key, null value)"
playground topic produce -t "$TOPIC" --nb-messages 1 --tombstone --key "$(order_key_schema 5)" --derive-key-schema-as AVRO

log "Waiting for the update and the delete in the Lightning Table"
wait_for_rows "SELECT ORDER_ID FROM $TOPIC" 9
log "✅ the Lightning Table has 9 rows: the tombstone deleted ORDER_KEY 5, the update of ORDER_KEY 2 did not add a row"
wait_for_rows "SELECT ORDER_ID FROM $TOPIC WHERE ORDER_ID = 5" 0
log "✅ ORDER_ID = 5 returns no row"

output=$(lightning_query "SELECT ORDER_ID, PRODUCT, QUANTITY, STATUS FROM $TOPIC WHERE ORDER_ID = 2")
echo "$output" | jq .
if [ "$(echo "$output" | jq 'length')" -ne 1 ] || [ "$(echo "$output" | jq -r '.[0].QUANTITY | tostring')" != "99" ] || [ "$(echo "$output" | jq -r '.[0].STATUS')" != "delivered" ]
then
    logerror "❌ ORDER_ID = 2 is not 1 row with QUANTITY 99 and STATUS delivered"
    exit 1
fi
log "✅ ORDER_ID = 2 is 1 row with the updated values (QUANTITY 99, STATUS delivered)"

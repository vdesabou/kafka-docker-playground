#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "14.0.99"
then
     logwarn "minimal supported connector version is 14.1.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

REALM="EXAMPLE.COM"
ES_PASSWORD="password"

# connector 16.0.0+ uses the Elasticsearch Java API Client and supports Elasticsearch 8.x and 9.x (7.x is no longer supported)
# connector < 16.0.0 uses the High Level REST Client 7.17 and supports Elasticsearch 7.x and 8.x (compatibility mode)
# CONNECTOR_TAG is not set with --connector-zip/--connector-jar, get the version from the artifact name in that case
connector_version="$CONNECTOR_TAG"
if [ -z "$connector_version" ] && [ ! -z "${CONNECTOR_ZIP}${CONNECTOR_JAR}" ]
then
     connector_version=$(basename "${CONNECTOR_ZIP:-$CONNECTOR_JAR}" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' | head -1)
fi

if [ -z "$ELASTIC_VERSION" ]
then
     if [ -z "$connector_version" ] || version_gt $connector_version "15.99.99"
     then
          export ELASTIC_VERSION="9.3.0"
     else
          export ELASTIC_VERSION="8.18.2"
     fi
fi
log "Connector version is ${connector_version:-unknown}, using Elasticsearch $ELASTIC_VERSION (set ELASTIC_VERSION to override)"

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.kerberos.yml"

log "⏳ Waiting for the KDC to create the realm and export the keytabs"
playground container logs --container kdc-server --wait-for-log "✅ KDC ready for realm ${REALM}" --max-wait 300

log "🔑 The Elasticsearch service keytab holds the HTTP/<host> principal"
playground container exec --container kdc-server --command "klist -ke /shared/HTTP.keytab"

log "⏳ Waiting for Elasticsearch"
MAX_WAIT=300
CUR_WAIT=0
until curl -s -u elastic:${ES_PASSWORD} 'http://localhost:9200/_cluster/health' | grep -q '"status"'
do
     sleep 5
     CUR_WAIT=$((CUR_WAIT+5))
     if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
     then
          logerror "❌ Elasticsearch did not start within ${MAX_WAIT} seconds"
          playground container logs --container elasticsearch --errors --no-follow
          exit 1
     fi
done

# 🔑 The Kerberos realm needs a Platinum licence. The trial is started with the container
# (xpack.license.self_generated.type=trial) and lasts 30 days, so every run of the example starts a new one.
log "The licence in use (the Kerberos realm is a Platinum feature, the trial enables it)"
curl -s -u elastic:${ES_PASSWORD} 'http://localhost:9200/_license?pretty' | tee /tmp/result.log
grep '"type" : "trial"' /tmp/result.log

log "An unauthenticated request is answered with a Negotiate challenge: the Kerberos realm is active"
curl -s -i 'http://localhost:9200/' > /tmp/result.log
head -5 /tmp/result.log
grep -i 'WWW-Authenticate: Negotiate' /tmp/result.log

# a Kerberos user has no role by default: map the principal to a role that can write to the index
# (the privileges the connector documents: monitor on the cluster, create_index, read, write and
# view_index_metadata on the indices)
log "Creating a role for the connector and mapping the Kerberos principal connectuser@${REALM} to it"
curl -s -u elastic:${ES_PASSWORD} -X PUT 'http://localhost:9200/_security/role/connect_writer' -H 'Content-Type: application/json' -d '{
  "cluster": ["monitor"],
  "indices": [
    {
      "names": ["test-elasticsearch-sink*"],
      "privileges": ["create_index", "read", "write", "view_index_metadata"]
    }
  ]
}'
echo
curl -s -u elastic:${ES_PASSWORD} -X PUT 'http://localhost:9200/_security/role_mapping/connect_kerberos' -H 'Content-Type: application/json' -d "{
  \"roles\": [\"connect_writer\"],
  \"enabled\": true,
  \"rules\": { \"field\": { \"username\": \"connectuser@${REALM}\" } }
}"
echo

log "Sending messages to topic test-elasticsearch-sink"
playground topic produce -t test-elasticsearch-sink --nb-messages 10 --forced-value '{"f1":"value%g"}' << 'EOF'
{
  "type": "record",
  "name": "myrecord",
  "fields": [
    {
      "name": "f1",
      "type": "string"
    }
  ]
}
EOF

log "Creating Elasticsearch Sink connector with Kerberos authentication"
# no connection.username and no connection.password: the connector authenticates with the keytab of
# connectuser (the file name must end with .keytab)
playground connector create-or-update --connector elasticsearch-sink-kerberos << EOF
{
     "connector.class": "io.confluent.connect.elasticsearch.ElasticsearchSinkConnector",
     "tasks.max": "1",
     "topics": "test-elasticsearch-sink",
     "key.ignore": "true",
     "connection.url": "http://elasticsearch.kerberos-demo.local:9200",
     "kerberos.user.principal": "connectuser@${REALM}",
     "kerberos.keytab.path": "/shared/connectuser.keytab"
}
EOF

log "Check that the data is available in Elasticsearch"
MAX_WAIT=180
CUR_WAIT=0
until [ "$(curl -s -u elastic:${ES_PASSWORD} 'http://localhost:9200/test-elasticsearch-sink/_count' | grep -o '"count":[0-9]*' | cut -d: -f2)" = "10" ]
do
     sleep 5
     CUR_WAIT=$((CUR_WAIT+5))
     if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
     then
          logerror "❌ the 10 records did not reach Elasticsearch within ${MAX_WAIT} seconds"
          playground connector status
          playground container logs --container connect --errors --no-follow
          exit 1
     fi
done

curl -s -u elastic:${ES_PASSWORD} 'http://localhost:9200/test-elasticsearch-sink/_search?pretty' > /tmp/result.log 2>&1
cat /tmp/result.log
grep "f1" /tmp/result.log | grep "value1"
grep "f1" /tmp/result.log | grep "value10"

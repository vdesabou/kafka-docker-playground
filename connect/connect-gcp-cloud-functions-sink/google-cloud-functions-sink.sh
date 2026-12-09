#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "1.2.4"
then
     logwarn "minimal supported connector version is 1.2.5 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

GCP_FUNCTION_REGION=${GCP_FUNCTION_REGION:-${1:-europe-west2}}
GCP_FUNCTION_FUNCTION=${GCP_FUNCTION_FUNCTION:-${2:-function-1}}

# the connector loads a service_account JSON key only: ADC is refused (see the GCP page of the docs)
GCP_CONNECTOR_NEEDS_SERVICE_ACCOUNT_KEY=true
handle_gcp_credentials

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"


log "Produce test data to the functions-messages topic in Kafka"
playground topic produce -t functions-messages --nb-messages 3 --key "key1" << 'EOF'
value%g
EOF

log "Creating Google Cloud Functions Sink connector"
playground connector create-or-update --connector gcp-functions  << EOF
{
    "connector.class": "io.confluent.connect.gcp.functions.GoogleCloudFunctionsSinkConnector",
    "tasks.max" : "1",
    "topics" : "functions-messages",
    "key.converter":"org.apache.kafka.connect.storage.StringConverter",
    "value.converter":"org.apache.kafka.connect.storage.StringConverter",
    "confluent.topic.bootstrap.servers": "broker:9092",
    "confluent.topic.replication.factor":1,
    "function.name": "$GCP_FUNCTION_FUNCTION",
    "project.id": "$GCP_PROJECT",
    "region": "$GCP_FUNCTION_REGION",
    "gcf.credentials.path": "/tmp/keyfile.json",
    "reporter.bootstrap.servers": "broker:9092",
    "reporter.error.topic.name": "test-error",
    "reporter.error.topic.replication.factor": 1,
    "reporter.error.topic.key.format": "string",
    "reporter.error.topic.value.format": "string",
    "reporter.result.topic.name": "test-result",
    "reporter.result.topic.key.format": "string",
    "reporter.result.topic.value.format": "string",
    "reporter.result.topic.replication.factor": 1
}
EOF

sleep 10

log "Confirm that the messages were delivered to the result topic in Kafka"
playground topic consume --topic test-result --min-expected-messages 3 --timeout 60

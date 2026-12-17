#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# A connector that sets confluent.topic.bootstrap.servers gets none of the license properties of the worker (all or
# nothing), so neither its security: on a secured cluster its license manager speaks plaintext to a SASL / SSL listener.
# After about 3 minutes: "Unexpected exception while validating license" / "License topic could not be created" /
# "Timed out waiting for a node assignment. Call: createTopics" (CP 8.1+, where the worker checks a license for every
# connector, community ones included).
#   plaintext (default): the license topic is on a port nobody listens to
#   any secured environment (playground run -f license-topic-unreachable.sh --environment sasl-plain): the right address,
#   without the security
if ! version_gt $TAG_BASE "8.0.99"
then
    logwarn "the Connect worker checks a license for every connector since CP 8.1, skipping with $TAG"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# fails the example when the status of the connector does not contain the text (repeated spaces squeezed: columns)
function expect_status () {
    if ! playground connector status --connector "$1" 2>&1 | tr -s ' ' | grep -qF -- "$(tr -s ' ' <<< "$2")"
    then
        logerror "❌ connector $1: expected \"$2\" in its status"
        playground connector status --connector "$1"
        exit 1
    fi
    log "✅ connector $1: $2"
}

if [ "${PLAYGROUND_ENVIRONMENT}" == "plaintext" ]
then
    license_bootstrap="broker:19092"
    log "plaintext: the license topic is on broker:19092, where no broker listens"
else
    license_bootstrap="broker:9092"
    log "${PLAYGROUND_ENVIRONMENT}: the license topic is on broker:9092, without any confluent.topic.security.protocol"
fi

playground topic produce -t filestream --nb-messages 10 --value '{"id": %g}'

log "Creating FileStream sink connector with its own confluent.topic.bootstrap.servers (fails after about 3 minutes)"
# --skip-automatic-connector-config: the playground would otherwise add the security of the environment to confluent.topic.*
playground connector create-or-update --connector filestream-sink --no-wait --skip-automatic-connector-config << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.topic.bootstrap.servers": "$license_bootstrap",
     "confluent.topic.replication.factor": "1"
}
EOF
playground connector wait --connector filestream-sink --state FAILED --max-wait 400
expect_status filestream-sink "Unexpected exception while validating license"
expect_status filestream-sink "License topic could not be created"
expect_status filestream-sink "Timed out waiting for a node assignment. Call: createTopics"
log "The license manager of the connector (client filestream-sink-license-manager) never got the metadata of the cluster"
set +e
playground container logs -c connect --grep "clientId=filestream-sink-license-manager" --no-follow | tail -5
set -e

log "Fix: no confluent.* key in the connector, it gets the bootstrap servers and the security of the worker"
playground connector delete --connector filestream-sink
playground connector create-or-update --connector filestream-sink << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter"
}
EOF
expect_status filestream-sink "✅ RUNNING   0:🟢 RUNNING"

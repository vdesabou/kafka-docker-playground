#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# The worker injects its confluent.license / confluent.topic / confluent.topic.* into every connector, all or nothing:
# a connector config with a single one of these keys, even "confluent.license": "", gets none of them, and fails with
# 'Missing required configuration "confluent.topic.bootstrap.servers" which has no default value.' (CP 8.1+, where the
# worker checks a license for every connector, community ones included)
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

playground topic produce -t filestream --nb-messages 10 --value '{"id": %g}'

log "A connector config with \"confluent.license\": \"\" (harmless before CP 8.1): connector validate sees nothing wrong"
playground connector validate --connector filestream-sink << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.license": ""
}
EOF

log "...but the worker injects none of its license properties, and the connector fails when it starts"
playground connector create-or-update --connector filestream-sink --no-wait << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.license": ""
}
EOF
playground connector wait --connector filestream-sink --state FAILED --max-wait 120
expect_status filestream-sink 'Missing required configuration "confluent.topic.bootstrap.servers" which has no default value.'

log "Fix 1: the connector sets all the license properties itself (the playground adds the security of the environment to confluent.topic.*)"
playground connector create-or-update --connector filestream-sink << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.license": "",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1"
}
EOF
expect_status filestream-sink "✅ RUNNING   0:🟢 RUNNING"

log "Fix 2 (the usual one): no confluent.* key in the connector, it gets the ones of the worker"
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
playground container logs -c connect --grep "Injecting Confluent license properties into connector 'filestream-sink'" --no-follow

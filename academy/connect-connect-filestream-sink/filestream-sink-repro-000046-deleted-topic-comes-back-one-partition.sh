#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.repro-000046-deleted-topic-comes-back-one-partition.yml"

log "Topic orders: 6 partitions, read by the FileStream sink connector"
playground topic create --topic orders --nb-partitions 6

playground connector create-or-update --connector filestream-sink << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "orders",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter"
}
EOF

playground topic produce -t orders --nb-messages 10 --forced-value '{"order": %g, "env": "test"}'
sleep 10

# 💥 the test data must go: the team deletes the topic, to create it again empty, with 6 partitions
log "🧹 Cleaning the test data: the topic is deleted"
playground topic delete --topic orders
sleep 30

log "... and created again, with 6 partitions"
playground topic create --topic orders --nb-partitions 6 || true

playground topic describe --topic orders

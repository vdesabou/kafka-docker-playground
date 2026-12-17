#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "8.1.99"
then
     logwarn "CP 8.2+ is required for the value.converter.schema.content configuration property (KIP-1054, KAFKA-16913, Apache Kafka 4.2.0)"
     exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

log "Sending messages to topic filestream"
# no schema is identified in that payload, so it is sent as is: a plain JSON record,
# without the "schema"/"payload" envelope JsonConverter usually requires

playground topic produce -t filestream --nb-messages 1 << 'EOF'
{
    "id": "emp_001",
    "name": "Kevin"
}
EOF

log "Creating FileStream Sink connector with schema content"
playground connector create-or-update --connector filestream-sink  << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.json.JsonConverter",
     "value.converter.schemas.enable": "true",
     "value.converter.schema.content": "{\"type\": \"struct\", \"fields\": [{ \"field\": \"id\", \"type\": \"string\", \"optional\": false },{ \"field\": \"name\", \"type\": \"string\", \"optional\": false }]}"
}
EOF

log "Verify we have received the data in file, with the schema applied by value.converter.schema.content"
expected="Struct{id=emp_001,name=Kevin}"
MAX_WAIT=60
CUR_WAIT=0
while ! playground container exec --container connect --command "cat /tmp/output.json" 2> /dev/null | grep -qF "$expected"
do
     sleep 2
     CUR_WAIT=$(( CUR_WAIT+2 ))
     if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
     then
          logerror "❌ $expected was not found in /tmp/output.json after $MAX_WAIT seconds"
          playground container exec --container connect --command "cat /tmp/output.json" || true
          exit 1
     fi
done
playground container exec --container connect --command "cat /tmp/output.json"
# Struct{id=emp_001,name=Kevin}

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

function check_connect_error () {
     expected_error="$1"
     errors=$(playground container logs --container connect --errors --since 5m)
     echo "$errors"
     if ! grep -qF "$expected_error" <<< "$errors"
     then
          logerror "❌ the connect logs do not contain the expected error: $expected_error"
          exit 1
     fi
     log "✅ the task failed with: $expected_error"
}

function check_output_file () {
     expected="$1"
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
     log "✅ $expected is in /tmp/output.json"
}

log "Sending a plain JSON record, without the \"schema\"/\"payload\" envelope, to topic filestream"
playground topic produce -t filestream --nb-messages 1 << 'EOF'
{
    "id": "emp_001",
    "name": "Kevin"
}
EOF

log "1️⃣ Before KIP-1054: the sink needs a schema, and the records do not carry one"
playground connector create-or-update --connector filestream-sink --no-wait << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.json.JsonConverter",
     "value.converter.schemas.enable": "true"
}
EOF
playground connector wait --connector filestream-sink --state FAILED --max-wait 120
check_connect_error 'JsonConverter with schemas.enable requires'
# org.apache.kafka.connect.errors.DataException: JsonConverter with schemas.enable requires "schema" and "payload"
# fields and may not contain additional fields. If you are trying to deserialize plain JSON data, set
# schemas.enable=false in your converter configuration.
#
# Before CP 8.2 the only ways out were to set schemas.enable=false (the sink then gets a schemaless Map, which a
# sink needing a schema refuses), to make the producer send the schema in every record, or to move to Schema
# Registry with the Avro, JSON Schema or Protobuf converter.

log "2️⃣ The fix (KIP-1054): the Connect schema given once, in value.converter.schema.content"
playground connector create-or-update --connector filestream-sink --no-wait << EOF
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
# the task configs changed, so the tasks are restarted by the update: --only-failed is there for the case where
# they are not, and does nothing when the task is already RUNNING again
playground connector restart --connector filestream-sink --only-failed
playground connector wait --connector filestream-sink --max-wait 180

log "The record that failed is read again, now with the schema of the configuration"
check_output_file "Struct{id=emp_001,name=Kevin}"

log "3️⃣ A record that does not match the schema: the required field name is missing"
playground topic produce -t filestream --nb-messages 1 << 'EOF'
{
    "id": "emp_002"
}
EOF
playground connector wait --connector filestream-sink --state FAILED --max-wait 120
check_connect_error 'Invalid null value for required STRING field'
# org.apache.kafka.connect.errors.DataException: Invalid null value for required STRING field
#
# The schema of the configuration is applied to every record of the topic: a field it declares as not optional
# must be in every record. A field of the record that the schema does not declare is ignored, silently.

log "4️⃣ The schema is a configuration: making name optional needs an update of the connector"
playground connector create-or-update --connector filestream-sink --no-wait << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.json.JsonConverter",
     "value.converter.schemas.enable": "true",
     "value.converter.schema.content": "{\"type\": \"struct\", \"fields\": [{ \"field\": \"id\", \"type\": \"string\", \"optional\": false },{ \"field\": \"name\", \"type\": \"string\", \"optional\": true }]}"
}
EOF
playground connector restart --connector filestream-sink --only-failed
playground connector wait --connector filestream-sink --max-wait 180

log "The record without name is written, with a null name"
check_output_file "Struct{id=emp_002}"
# the records that were not committed before the failure are written again: /tmp/output.json can hold
# Struct{id=emp_001,name=Kevin} twice, as any sink does when its task is restarted before the offsets are committed

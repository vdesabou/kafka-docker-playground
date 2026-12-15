#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# errors.retry.timeout / errors.retry.delay.max.ms: which converter errors Connect retries before the DLQ (or before
# failing the task), and which it does not. Only org.apache.kafka.connect.errors.RetriableException is retried
# (RetryWithToleranceOperator), and the AvroConverter throws it only when Schema Registry answers 408, 500, 503 or 504

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.retry.yml"

# status of task 0 of connector $1 (empty while it has no task)
function task_state () {
    playground --output-level ERROR connector status --connector "$1" --json 2>/dev/null | jq -r '(if type == "array" then .[0] else . end) | .tasks[0].state // empty' 2>/dev/null
}

# number of records of topic $1 (0 when the topic does not exist)
function record_count () {
    local count
    count=$(playground --output-level ERROR topic consume -t "$1" --count 2>/dev/null | tail -1 | tr -d ' ')
    if [[ "$count" =~ ^[0-9]+$ ]]
    then
        echo "$count"
    else
        echo 0
    fi
}

# number of lines of file $1 in the connect container
function line_count () {
    playground --output-level ERROR container exec --container connect --command "bash -c 'wc -l < $1 2>/dev/null || echo 0'" | tail -1 | tr -d ' \r'
}

log "Sending 10 Avro records to topic avro-topic (schema registered in Schema Registry)"
playground topic produce -t avro-topic --nb-messages 10 < ../../scripts/cli/predefined-schemas/avro/lead.avsc

log "Step 1: Schema Registry unreachable: NOT retried, the records go to the DLQ at once"
log "killing the schema-registry container: the AvroConverter gets UnknownHostException (Connection refused for a stopped host)"
playground container kill --container schema-registry

start=$SECONDS
playground connector create-or-update --connector filestream-sink-unreachable << EOF
{
    "tasks.max": "1",
    "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
    "topics": "avro-topic",
    "file": "/tmp/output-unreachable.json",

    "errors.retry.timeout": "120000",
    "errors.retry.delay.max.ms": "5000",

    "errors.tolerance": "all",
    "errors.deadletterqueue.topic.name": "dlq-unreachable",
    "errors.deadletterqueue.topic.replication.factor": "1",
    "errors.deadletterqueue.context.headers.enable": "true",
    "errors.log.enable": "true"
}
EOF

playground topic wait-for-records --topic dlq-unreachable --min-expected-messages 10 --max-wait 90
elapsed=$((SECONDS-start))
log "⏱️ 10 records in dlq-unreachable $elapsed seconds after the connector was created, with errors.retry.timeout=120000"
if [ $elapsed -ge 120 ]
then
    logerror "❌ the records reached the DLQ after the retry timeout: they were retried"
    exit 1
fi
playground topic dlq inspect --topic dlq-unreachable
inspect=$(playground --output-level ERROR topic dlq inspect --topic dlq-unreachable 2>&1)
if ! grep -q "org.apache.kafka.common.errors.NetworkException" <<< "$inspect"
then
    logerror "❌ expected org.apache.kafka.common.errors.NetworkException in the DLQ headers"
    exit 1
fi
log "💡 NetworkException is a org.apache.kafka.common.errors.RetriableException, not a org.apache.kafka.connect.errors.RetriableException: errors.retry.timeout does not apply"

playground connector delete --connector filestream-sink-unreachable
playground container restart --container schema-registry
retries=0
until playground schema get --subject avro-topic-value > /dev/null 2>&1
do
    retries=$((retries+1))
    if [ $retries -gt 60 ]
    then
        logerror "❌ schema-registry is not available after 120 seconds"
        exit 1
    fi
    sleep 2
done

log "Step 2: Schema Registry answers 503 (a load balancer in front of it, all nodes down), default subject name strategy: NOT retried either"
playground tools http-server reset
playground tools http-server set-response --status-code 503 --body '{"error_code": 50301, "message": "Service Unavailable"}'

# since CP 8.x the default value.subject.name.strategy is AssociatedNameStrategy: it first asks
# GET /associations/resources/-/<topic>, falls back to TopicNameStrategy only on a 404, and rethrows any other error,
# which the AvroConverter turns into a DataException (not retriable)
start=$SECONDS
playground connector create-or-update --connector filestream-sink-503-default << EOF
{
    "tasks.max": "1",
    "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
    "topics": "avro-topic",
    "file": "/tmp/output-503-default.json",
    "value.converter": "io.confluent.connect.avro.AvroConverter",
    "value.converter.schema.registry.url": "http://httpserver:9006",

    "errors.retry.timeout": "120000",
    "errors.retry.delay.max.ms": "5000",

    "errors.tolerance": "all",
    "errors.deadletterqueue.topic.name": "dlq-503-default",
    "errors.deadletterqueue.topic.replication.factor": "1",
    "errors.deadletterqueue.context.headers.enable": "true",
    "errors.log.enable": "true"
}
EOF
playground tools http-server requests --min-expected-requests 1 --max-wait 60 --last 3
if playground --output-level ERROR tools http-server requests --last 0 --json 2>/dev/null | jq -e '[.requests[] | select(.url | startswith("/associations/"))] | length > 0' > /dev/null
then
    playground topic wait-for-records --topic dlq-503-default --min-expected-messages 10 --max-wait 90
    elapsed=$((SECONDS-start))
    log "⏱️ 10 records in dlq-503-default $elapsed seconds after the connector was created, with errors.retry.timeout=120000"
    playground topic dlq inspect --topic dlq-503-default --output-dir /tmp
    inspect=$(playground --output-level ERROR topic dlq inspect --topic dlq-503-default --output-dir /tmp 2>&1)
    if [ $elapsed -ge 120 ] || ! grep -q "org.apache.kafka.connect.errors.DataException" <<< "$inspect" || ! grep -q "error code: 50301" <<< "$inspect"
    then
        logerror "❌ expected the 10 records in the DLQ before the retry timeout, with a DataException caused by the 503"
        exit 1
    fi
    log "💡 the 503 of the associations lookup is rethrown as a DataException: with the default subject name strategy, a 503 is not retried"
else
    logwarn "⚠️ no request to /associations: the default subject name strategy of this CP version does not look up associations"
fi
playground connector delete --connector filestream-sink-503-default
playground tools http-server reset
playground tools http-server set-response --status-code 503 --body '{"error_code": 50301, "message": "Service Unavailable"}'

log "Step 3: Schema Registry answers 503, value.subject.name.strategy=TopicNameStrategy: retried, nothing lost"
# the retries are only logged at DEBUG
playground debug log-level set --package org.apache.kafka.connect.runtime.errors --level DEBUG

playground connector create-or-update --connector filestream-sink-503 << EOF
{
    "tasks.max": "1",
    "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
    "topics": "avro-topic",
    "file": "/tmp/output-503.json",
    "value.converter": "io.confluent.connect.avro.AvroConverter",
    "value.converter.schema.registry.url": "http://httpserver:9006",
    "value.converter.value.subject.name.strategy": "io.confluent.kafka.serializers.subject.TopicNameStrategy",

    "errors.retry.timeout": "180000",
    "errors.retry.delay.max.ms": "5000",

    "errors.tolerance": "all",
    "errors.deadletterqueue.topic.name": "dlq-503",
    "errors.deadletterqueue.topic.replication.factor": "1",
    "errors.deadletterqueue.context.headers.enable": "true",
    "errors.log.enable": "true"
}
EOF

log "the task retries the first record: every request to the schema registry gets 503"
playground tools http-server requests --min-expected-requests 5 --max-wait 60 --last 5
sleep 15
state=$(task_state filestream-sink-503)
nb_dlq=$(record_count dlq-503)
nb_lines=$(line_count /tmp/output-503.json)
log "🔎 30 seconds of 503: task $state, $nb_dlq record(s) in dlq-503, $nb_lines line(s) written"
playground connector status --connector filestream-sink-503
if [ "$state" != "RUNNING" ] || [ "$nb_dlq" != "0" ] || [ "$nb_lines" != "0" ]
then
    logerror "❌ expected a RUNNING task, an empty DLQ and nothing written while the records are retried"
    exit 1
fi
playground container logs --container connect --no-follow --since 1m --grep "Sleeping for up to" --tail 5
log "💡 a task that retries is RUNNING, writes nothing and logs nothing at INFO: the consumer lag grows (the retries show in DEBUG of org.apache.kafka.connect.runtime.errors.RetryWithToleranceOperator)"

log "Schema Registry is back: the stand-in answers with the schema"
schema_body=$(jq -c '{subject: "avro-topic-value", version: 1, id: 1, schema: tojson}' ../../scripts/cli/predefined-schemas/avro/lead.avsc)
playground tools http-server set-response --status-code 200 --body "$schema_body"

MAX_WAIT=120
CUR_WAIT=0
while [ "$(line_count /tmp/output-503.json)" != "10" ]
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
    then
        logerror "❌ /tmp/output-503.json has $(line_count /tmp/output-503.json) lines, expected 10"
        exit 1
    fi
done
nb_dlq=$(record_count dlq-503)
log "✅ the 10 records are in /tmp/output-503.json, $nb_dlq in dlq-503"
if [ "$nb_dlq" != "0" ]
then
    logerror "❌ expected no record in dlq-503"
    exit 1
fi
playground connector delete --connector filestream-sink-503

log "Step 4: retries exhausted with errors.tolerance=none (the default): the task fails after errors.retry.timeout"
playground tools http-server set-response --status-code 503 --body '{"error_code": 50301, "message": "Service Unavailable"}'
start=$SECONDS
playground connector create-or-update --connector filestream-sink-none << EOF
{
    "tasks.max": "1",
    "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
    "topics": "avro-topic",
    "file": "/tmp/output-none.json",
    "value.converter": "io.confluent.connect.avro.AvroConverter",
    "value.converter.schema.registry.url": "http://httpserver:9006",
    "value.converter.value.subject.name.strategy": "io.confluent.kafka.serializers.subject.TopicNameStrategy",

    "errors.retry.timeout": "30000",
    "errors.retry.delay.max.ms": "5000"
}
EOF

MAX_WAIT=120
CUR_WAIT=0
while [ "$(task_state filestream-sink-none)" != "FAILED" ]
do
    sleep 2
    CUR_WAIT=$(( CUR_WAIT+2 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
    then
        logerror "❌ the task of filestream-sink-none is not FAILED after $MAX_WAIT seconds"
        exit 1
    fi
done
elapsed=$((SECONDS-start))
log "⏱️ task FAILED $elapsed seconds after the connector was created, with errors.retry.timeout=30000"
playground connector status --connector filestream-sink-none || true
trace=$(playground --output-level ERROR connector status --connector filestream-sink-none --json 2>/dev/null | jq -r '(if type == "array" then .[0] else . end) | .tasks[0].trace // empty')
if ! grep -q "Tolerance exceeded in error handler" <<< "$trace" || ! grep -q "org.apache.kafka.connect.errors.RetriableException" <<< "$trace"
then
    logerror "❌ expected 'Tolerance exceeded in error handler' caused by a RetriableException in the task trace"
    exit 1
fi
if [ $elapsed -lt 30 ]
then
    logerror "❌ the task failed before errors.retry.timeout (30 s): it was not retried"
    exit 1
fi
grep -E "Tolerance exceeded|RetriableException|TimeoutException|RestClientException" <<< "$trace" | head -5

playground tools http-server reset

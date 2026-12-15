#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# KIP-618 (Apache Kafka 3.3+): exactly-once source connectors. On the worker, exactly.once.source.support=enabled; on
# the connector, exactly.once.support, transaction.boundary and its own offsets topic (offsets.storage.topic)
if ! version_gt $TAG_BASE "7.2.99"
then
    logwarn "exactly-once source connectors need CP 7.3 (Apache Kafka 3.3) or later"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# number of records of the topic, committed ones only (a read_uncommitted consumer also sees the aborted ones)
function nb_records () {
    playground topic consume --topic lines --isolation-level read_committed --max-messages -1 --count 2>/dev/null | tail -1
}

log "1️⃣ the worker runs with exactly.once.source.support=enabled (default: disabled)"
playground container get-properties --container connect | grep -E "^exactly.once.source.support|^group.id|^offset.storage.topic"

log "Writing 500 lines in /tmp/lines.txt of the connect container"
playground container exec --container connect --command "seq -f 'line %g' 1 500 > /tmp/lines.txt"

log "2️⃣ a source with exactly.once.support=required, transaction.boundary=interval and its own offsets topic"
playground connector create-or-update --connector filestream-eos << EOF
{
  "connector.class": "org.apache.kafka.connect.file.FileStreamSourceConnector",
  "file": "/tmp/lines.txt",
  "topic": "lines",
  "tasks.max": "1",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter": "org.apache.kafka.connect.storage.StringConverter",
  "exactly.once.support": "required",
  "transaction.boundary": "interval",
  "transaction.boundary.interval.ms": "5000",
  "offsets.storage.topic": "filestream-eos-offsets"
}
EOF
playground topic consume --topic lines --min-expected-messages 500 --timeout 120 --isolation-level read_committed --max-messages 2

log "📋 the records and the offsets are committed in the same transaction, by the producer of the task:"
playground broker transactions list
transactional_id=$(playground broker transactions list 2>/dev/null | grep -o "connect-cluster-filestream-eos-0" | head -1)
if [[ -z "$transactional_id" ]]
then
    logerror "❌ expected the transactional id connect-cluster-filestream-eos-0 (<group.id>-<connector>-<task>)"
    exit 1
fi
log "✅ transactional id of the task: $transactional_id (<group.id>-<connector>-<task>)"

log "📋 the offsets go to the topic of the connector, and also to the offsets topic of the worker (the secondary store):"
playground topic consume --topic filestream-eos-offsets --max-messages 1
playground topic consume --topic connect-offsets --max-messages 1
for offsets_topic in filestream-eos-offsets connect-offsets
do
    if [[ "$(playground topic consume --topic $offsets_topic --max-messages -1 --count 2>/dev/null | tail -1)" == "0" ]]
    then
        logerror "❌ no offset record in $offsets_topic"
        exit 1
    fi
done

log "3️⃣ preflight validation: a connector that does not implement the exactly-once API is refused with exactly.once.support=required"
set +e
playground connector create-or-update --connector datagen-eos > /tmp/datagen-eos.log 2>&1 << EOF
{
  "connector.class": "io.confluent.kafka.connect.datagen.DatagenConnector",
  "kafka.topic": "users",
  "quickstart": "users",
  "tasks.max": "1",
  "exactly.once.support": "required"
}
EOF
set -e
grep -o "The connector does not implement the API required for preflight validation of exactly-once source support.*" /tmp/datagen-eos.log | head -1 | cut -c1-300
if ! grep -q "does not implement the API required for preflight validation" /tmp/datagen-eos.log
then
    logerror "❌ expected datagen to be refused with exactly.once.support=required"
    exit 1
fi
log "🎓 exactly.once.support=requested (the default) skips that check: the connector is created, without the guarantee"

log "📋 the same for a transaction boundary the connector does not define itself:"
set +e
playground connector create-or-update --connector filestream-boundary > /tmp/filestream-boundary.log 2>&1 << EOF
{
  "connector.class": "org.apache.kafka.connect.file.FileStreamSourceConnector",
  "file": "/tmp/lines.txt",
  "topic": "lines-2",
  "tasks.max": "1",
  "transaction.boundary": "connector"
}
EOF
set -e
grep -o "The connector does not support connector-defined transaction boundaries.*" /tmp/filestream-boundary.log | head -1 | cut -c1-300
if ! grep -q "does not support connector-defined transaction boundaries" /tmp/filestream-boundary.log
then
    logerror "❌ expected transaction.boundary=connector to be refused for the FileStream source"
    exit 1
fi

log "4️⃣ ⚠️ changing offsets.storage.topic: the connector reads its source from the beginning again"
position=$(playground connector offsets get --connector filestream-eos --json 2>/dev/null | jq -r '.[0].offsets[0].offset.position')
log "📋 position before the change: $position"
playground connector create-or-update --connector filestream-eos << EOF
{
  "connector.class": "org.apache.kafka.connect.file.FileStreamSourceConnector",
  "file": "/tmp/lines.txt",
  "topic": "lines",
  "tasks.max": "1",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter": "org.apache.kafka.connect.storage.StringConverter",
  "exactly.once.support": "required",
  "transaction.boundary": "interval",
  "transaction.boundary.interval.ms": "5000",
  "offsets.storage.topic": "filestream-eos-offsets-v2"
}
EOF
playground topic consume --topic lines --min-expected-messages 1000 --timeout 120 --isolation-level read_committed --max-messages 1
nb=$(nb_records)
log "📋 the topic now holds $nb records for 500 lines: the 500 of the start are there twice"
if [[ "$nb" != "1000" ]]; then
    logerror "❌ expected the 500 lines to be read again (1000 records), got $nb"
    exit 1
fi
log "📋 playground connector offsets get still answers the position, read from the offsets topic of the worker:"
playground connector offsets get --connector filestream-eos

log "5️⃣ what to do instead: set the offsets of the connector on the new topic before it starts"
log "🎓 recreate it with --initial-state STOPPED on the new offsets topic, playground connector offsets alter to write"
log "🎓 the position ($position here), then playground connector resume: see the README and deep-dive-offsets-and-lag"
log "🎓 (offsets alter opens the offsets in an editor, so it is not scripted here)"

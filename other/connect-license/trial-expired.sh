#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# Since CP 8.1, the Confluent Enterprise worker checks a license before starting any connector, community ones included.
# Without a license key, the first component that needs one stores a 30-day trial in _confluent-command: this example
# moves the clock of the worker 31 days ahead to get "Stored License has expired", the error that comes back every month
# when the "fix" is to delete the topic.
if ! version_gt $TAG_BASE "8.0.99"
then
    logwarn "the Connect worker checks a license for every connector since CP 8.1 (8.0 only logs a WARN), skipping with $TAG"
    exit 111
fi

# 3 brokers: a single broker gets the developer license ("License for single cluster, single node"), which never expires
export ENABLE_KAFKA_NODES=true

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

# the claims of the license stored in _confluent-command (the payload of the last JWT of the topic)
function show_stored_license () {
    playground topic consume --topic _confluent-command --max-messages 50 2> /dev/null \
        | LC_ALL=C grep -ao 'eyJ[A-Za-z0-9_-]*\.eyJ[A-Za-z0-9_-]*' | tail -1 | cut -d. -f2 | tr '_-' '/+' \
        | { read -r p; while [ $(( ${#p} % 4 )) -ne 0 ]; do p="$p="; done; echo "$p" | base64 -d; } > /tmp/license-claims.json
    log "📜 license stored in _confluent-command: $(jq -c '{licenseType, aud, sub, exp, expires: (.exp | todate)}' /tmp/license-claims.json)"
}

log "The brokers start a 30-day trial"
playground container logs -c broker --grep "LicenseNotificationManager" --no-follow

playground topic create --topic filestream --nb-partitions 1 --replication-factor 3
playground topic produce -t filestream --nb-messages 10 --value '{"id": %g}'

log "Creating FileStream sink connector: the worker validates the license before starting it"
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
playground container logs -c connect --grep "Validating Confluent License" --no-follow
show_stored_license
first_exp=$(jq -r .exp /tmp/license-claims.json)

log "Moving the clock of the worker 31 days ahead: the trial expires"
# the brokers keep the real time: let them accept the records of a worker 31 days in the future
playground broker config set --key log.message.timestamp.after.max.ms --value 9223372036854775807
playground debug clock --container connect --offset +31d
playground connector wait --connector filestream-sink --state FAILED --max-wait 180
expect_status filestream-sink "Error validating license"
expect_status filestream-sink "Stored License has expired. Please install a valid license."
# the check runs when the connector starts: its task, started without any check, keeps running
expect_status filestream-sink "❌ FAILED   0:🟢 RUNNING"

log "Deleting _confluent-command \"fixes\" it: the next start stores a new 30-day trial"
playground topic delete --topic _confluent-command
playground connector restart --connector filestream-sink
playground connector wait --connector filestream-sink --max-wait 180
show_stored_license
second_exp=$(jq -r .exp /tmp/license-claims.json)
if [ "$second_exp" -le "$first_exp" ]
then
    logerror "❌ the trial stored after the deletion should expire later than the first one"
    exit 1
fi
log "✅ a new trial, which expires $(( (second_exp - first_exp) / 86400 )) days after the first one: the error comes back then"

log "Back to real time"
playground debug clock --container connect --reset
# the trial stored meanwhile was written 31 days in the future: start again from a trial of today
playground topic delete --topic _confluent-command
playground connector restart --connector filestream-sink
playground connector wait --connector filestream-sink --max-wait 180

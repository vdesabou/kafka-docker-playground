#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# A worker given a value that is not a license key (a placeholder, a truncated copy, a ${...} that did not resolve) fails
# every connector with "Supplied license is invalid. License does not match expected form.": the trial stored in
# _confluent-command is not used as a fallback (CP 8.1+, where the worker checks a license for every connector,
# community ones included). The value is the one of INVALID_LICENSE_VALUE (default: not-a-license), in
# docker-compose.plaintext.invalid-license.yml.
if ! version_gt $TAG_BASE "8.0.99"
then
    logwarn "the Connect worker checks a license for every connector since CP 8.1, skipping with $TAG"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.invalid-license.yml"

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

log "Creating FileStream sink connector on a worker whose confluent.license is not a license key"
playground connector create-or-update --connector filestream-sink --no-wait << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter"
}
EOF
playground connector wait --connector filestream-sink --state FAILED --max-wait 120
expect_status filestream-sink "Error validating license"
expect_status filestream-sink "Supplied license is invalid. License does not match expected form."
# the record quotes the value it refused: a customer log with a real (refused) key in it holds that key
logwarn "the error quotes the value it refused (here: ${INVALID_LICENSE_VALUE:-not-a-license}): treat logs with a real key in them as you would treat the key"

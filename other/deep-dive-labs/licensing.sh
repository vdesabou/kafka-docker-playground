#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh
source ${DIR}/lab-utils.bash

# lab of https://kafka-docker-playground.io/#/deep-dive-licensing
lab_require_plaintext
if ! version_gt $TAG_BASE "8.0.99"
then
    logwarn "the Connect worker checks a license for every connector since CP 8.1, skipping with $TAG"
    exit 111
fi
# Control Center adds nothing to this lab
unset ENABLE_CONTROL_CENTER
# 3 brokers: a single broker gets the developer license, which never expires, the 30-day trial needs 3
export ENABLE_KAFKA_NODES=true
lab_start_environment

# the claims of the license stored in _confluent-command (the payload of the last JWT of the topic)
function stored_license_claims () {
    playground topic consume --topic _confluent-command --max-messages 50 2> /dev/null \
        | LC_ALL=C grep -ao 'eyJ[A-Za-z0-9_-]*\.eyJ[A-Za-z0-9_-]*' | tail -1 | cut -d. -f2 | tr '_-' '/+' \
        | { read -r p; while [ $(( ${#p} % 4 )) -ne 0 ]; do p="$p="; done; echo "$p" | base64 -d; }
    echo
}

log "Step 1: the brokers start a 30-day trial (3 brokers)"
lab_run playground container logs -c broker --grep "LicenseNotificationManager" --no-follow
lab_expect_contains "Trial license for Confluent Enterprise expires in"

log "Step 2: the worker checks a license before starting any connector, FileStream included"
lab_create_filestream_sink
lab_run playground container logs -c connect --grep "Injecting Confluent license properties" --no-follow
lab_expect_contains "Injecting Confluent license properties into connector 'filestream-sink'"
lab_run playground container logs -c connect --grep "Validating Confluent License" --no-follow
lab_expect_contains "[filestream-sink|worker] Validating Confluent License (org.apache.kafka.connect.runtime.licensing.ConnectWorkerLicenseManager"
lab_run playground connector show-config --connector filestream-sink
lab_expect_not_contains "confluent.topic" "the injected properties are not in the config of the connector"

log "Step 3: the trial is a record of _confluent-command"
lab_run stored_license_claims
lab_expect_contains '"aud":"trial"'
lab_expect_contains '"licenseType":"trial"'
first_exp=$(jq -r .exp <<< "$LAB_OUTPUT")

log "Step 4: 31 days later, the trial has expired"
# the brokers keep the real time: let them accept the records of a worker 31 days in the future
playground broker config set --key log.message.timestamp.after.max.ms --value 9223372036854775807
lab_run playground debug clock --container connect --offset +31d
lab_expect_contains "offset +31d"
lab_run playground connector wait --connector filestream-sink --state FAILED --max-wait 180
lab_run playground connector status --connector filestream-sink
lab_expect_contains "connector: org.apache.kafka.connect.errors.ConnectException: Error validating license"
lab_expect_contains "Caused by: io.confluent.license.ExpiredLicensesException: Stored License has expired. Please install a valid license."
lab_expect_contains "❌ FAILED 0:🟢 RUNNING" "the connector is FAILED, its task still runs"
lab_run playground container logs -c connect --errors
lab_expect_contains "Stored License has expired. Please install a valid license."

log "Step 5: deleting the topic \"fixes\" it, with a new 30-day trial"
playground topic delete --topic _confluent-command
lab_run playground connector restart --connector filestream-sink
playground connector wait --connector filestream-sink --max-wait 180
lab_run stored_license_claims
lab_expect_contains '"licenseType":"trial"'
second_exp=$(jq -r .exp <<< "$LAB_OUTPUT")
if [ "$second_exp" -le "$first_exp" ]
then
    logerror "❌ the trial stored after the deletion should expire later than the first one ($second_exp <= $first_exp)"
    exit 1
fi
log "✅ new trial: expires $(( (second_exp - first_exp) / 86400 )) days after the first one"

log "Step 6: back to real time"
lab_run playground debug clock --container connect --reset
lab_expect_contains "no fake clock"
# the trial of step 5 was written 31 days in the future: start again from a trial of today
playground topic delete --topic _confluent-command
playground connector restart --connector filestream-sink
playground connector wait --connector filestream-sink --max-wait 180

log "Step 7: one confluent.* key in a connector turns the injection off"
lab_run playground connector validate --connector filestream-sink2 << 'EOT'
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output2.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.license": ""
}
EOT
lab_expect_contains "connector config is valid" "validate does not see it"
playground connector create-or-update --connector filestream-sink2 --no-wait << 'EOT'
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output2.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.license": ""
}
EOT
lab_run playground connector wait --connector filestream-sink2 --state FAILED --max-wait 120
lab_run playground connector status --connector filestream-sink2
lab_expect_contains 'connector: org.apache.kafka.common.config.ConfigException: Missing required configuration "confluent.topic.bootstrap.servers" which has no default value.'
playground connector create-or-update --connector filestream-sink2 << 'EOT'
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output2.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.license": "",
     "confluent.topic.bootstrap.servers": "broker:9092"
}
EOT
lab_run playground connector status --connector filestream-sink2
lab_expect_contains "✅ RUNNING 0:🟢 RUNNING" "with its own confluent.topic.bootstrap.servers"
playground connector delete --connector filestream-sink2

log "Step 8: a license topic the worker cannot reach fails after about 3 minutes"
playground connector create-or-update --connector filestream-sink3 --no-wait << 'EOT'
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output3.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.topic.bootstrap.servers": "broker:19092"
}
EOT
lab_run playground connector wait --connector filestream-sink3 --state FAILED --max-wait 400
lab_run playground connector status --connector filestream-sink3
lab_expect_contains "connector: org.apache.kafka.connect.errors.ConnectException: Unexpected exception while validating license"
lab_expect_contains "Caused by: org.apache.kafka.common.errors.TimeoutException: License topic could not be created"
lab_expect_contains "Caused by: org.apache.kafka.common.errors.TimeoutException: Timed out waiting for a node assignment. Call: createTopics"
playground connector delete --connector filestream-sink3

log "Step 9: a license key that is not valid fails every connector, the trial is not used"
playground container set-environment-variables -c connect --env "CONNECT_CONFLUENT_LICENSE: not-a-license"
lab_run playground connector wait --connector filestream-sink --state FAILED --max-wait 180
lab_run playground connector status --connector filestream-sink
lab_expect_contains "Caused by: io.confluent.license.InvalidLicenseException: Supplied license is invalid. License does not match expected form."
playground container set-environment-variables -c connect --restore-original-values
playground connector wait --connector filestream-sink --max-wait 180

log "✅ all the outputs of the page are as expected"

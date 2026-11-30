#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# this exercise is about SASL/SCRAM: it needs the sasl-scram environment (SCRAM-SHA-256 on every listener)
playground start-environment --environment sasl-scram --docker-compose-override-file "${PWD}/docker-compose.sasl-scram.repro-000044-sink-refused-scram-credential-of-another-mechanism.yml"

playground topic produce -t payments --nb-messages 3 --forced-value '{"payment": %g}'

# 💥 the onboarding script of the security team, written for their other cluster (SCRAM-SHA-512)
log "The security team creates the user of the payments team"
playground broker scram set --user payments-app --mechanism SCRAM-SHA-512 --password payments-app-secret

log "Creating the FileStream sink connector, as payments-app"
set +e
playground connector create-or-update --connector filestream-sink << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "payments",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "consumer.override.sasl.jaas.config": "org.apache.kafka.common.security.scram.ScramLoginModule required username=\"payments-app\" password=\"payments-app-secret\";"
}
EOF
set -e
sleep 15
playground connector status --connector filestream-sink || true

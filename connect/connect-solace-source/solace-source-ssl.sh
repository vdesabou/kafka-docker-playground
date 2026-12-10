#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if [ ! -z "$GITHUB_RUN_NUMBER" ]
then
    # running with CI
    if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
    then
        logwarn "skipping as failing on github ci with cfk"
        exit 111
    fi
fi

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "1.1.99"
then
     logwarn "minimal supported connector version is 1.2.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

function wait_for_solace () {
     MAX_WAIT=600
     log "⌛ Waiting up to $MAX_WAIT seconds for Solace to startup"
     # Use playground logs so readiness wait works for both Docker and CFK environments.
     playground container logs --container solace --wait-for-log "Running pre-startup checks" --max-wait "$MAX_WAIT"
     log "Solace is started!"
     sleep 30
}

# Solace JMS client, not bundled in the connector: versions that don't bundle commons-lang 2.6 need 10.13.0 or later
SOLACE_JMS_VERSION=${SOLACE_JMS_VERSION:-"10.19.0"}

cd ../../connect/connect-solace-source
if [ ! -f ${DIR}/sol-jms-${SOLACE_JMS_VERSION}.jar ]
then
     log "Downloading sol-jms-${SOLACE_JMS_VERSION}.jar"
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/com/solacesystems/sol-jms/${SOLACE_JMS_VERSION}/sol-jms-${SOLACE_JMS_VERSION}.jar
fi
cd -

cd ../../connect/connect-solace-source

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-solace-source/lib/
cp ../../connect/connect-solace-source/sol-jms-${SOLACE_JMS_VERSION}.jar ../../confluent-hub/confluentinc-kafka-connect-solace-source/lib/sol-jms-${SOLACE_JMS_VERSION}.jar
cd -
log "Generating a CA, a server certificate for solace and a truststore for connect"
mkdir -p ../../connect/connect-solace-source/security
cd ../../connect/connect-solace-source/security
playground tools cert create --output-folder "$PWD" --container connect --container solace
# the broker takes one PEM file with the server certificate and its private key (PEM blocks only, without the "Bag Attributes" lines)
sed -n '/-----BEGIN/,/-----END/p' solace.certificate.pem solace.key > solace-server.pem
chmod 644 solace-server.pem
cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.ssl.yml"

wait_for_solace
log "Solace UI is accessible at http://127.0.0.1:8080 (admin/admin)"

log "Create the queue connector-quickstart in the default Message VPN using CLI"
run_solace_cli_script_with_retry "create_queue_cmd" "queue creation"

# Setting message.timestamp.type=LogAppendTime otherwise we have CreateTime:0
playground topic create --topic from-solace-messages --nb-partitions 1
playground topic alter --topic from-solace-messages --add-config message.timestamp.type=LogAppendTime

log "Publish messages to the Solace queue using the REST endpoint"

for i in 1000 1001 1002
do
     curl -X POST -d "m1" http://localhost:9000/Queue/connector-quickstart -H "Content-Type: text/plain" -H "Solace-Message-ID: $i"
done

log "Checking that SMF over TLS (port 55443) presents the certificate signed by our CA"
openssl s_client -connect localhost:55443 -servername solace -CAfile ../../connect/connect-solace-source/security/snakeoil-ca-1.crt < /dev/null 2>/dev/null | grep -E "subject=|Verify return code"

log "Creating Solace source connector (SMF over TLS, certificate validated with a truststore)"
playground connector create-or-update --connector solace-source-ssl  << EOF
{
     "connector.class": "io.confluent.connect.solace.SolaceSourceConnector",
     "tasks.max": "1",
     "kafka.topic": "from-solace-messages",
     "solace.host": "smfs://solace:55443",
     "solace.ssl.validate.certificate": "true",
     "solace.ssl.truststore.path": "/tmp/truststore.jks",
     "solace.ssl.truststore.password": "confluent",
     "_comment": "a keystore is required by the connector validation even for TLS without client certificate authentication",
     "solace.ssl.keystore.path": "/tmp/keystore.jks",
     "solace.ssl.keystore.password": "confluent",
     "solace.username": "admin",
     "solace.password": "admin",
     "jms.destination.type": "queue",
     "jms.destination.name": "connector-quickstart",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1"
}
EOF

sleep 10

log "Verifying topic from-solace-messages"
playground topic consume --topic from-solace-messages --min-expected-messages 3 --timeout 60

sleep 5

log "Asserting that Solace queue connector-quickstart is empty after connector processing (commitRecord deletes the messages)"
playground mq wait --container solace --queue connector-quickstart --max-expected-messages 0 --max-wait 60


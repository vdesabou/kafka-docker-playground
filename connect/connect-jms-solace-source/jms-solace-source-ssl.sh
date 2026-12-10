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

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "12.1.99"
then
     logwarn "minimal supported connector version is 12.2.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

function wait_for_solace () {
     MAX_WAIT=240
     log "⌛ Waiting up to $MAX_WAIT seconds for Solace to startup"
     # Use playground logs so readiness wait works for both Docker and CFK environments.
     playground container logs --container solace --wait-for-log "Running pre-startup checks" --max-wait "$MAX_WAIT"
     log "Solace is started!"
     sleep 30
}

if [ ! -f ${DIR}/sol-jms-10.6.4.jar ]
then
     log "Downloading sol-jms-10.6.4.jar"
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/com/solacesystems/sol-jms/10.6.4/sol-jms-10.6.4.jar
fi

if [ ! -f ${DIR}/commons-lang-2.6.jar ]
then
     log "Downloading commons-lang-2.6.jar"
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/commons-lang/commons-lang/2.6/commons-lang-2.6.jar
fi

cd ../../connect/connect-jms-solace-source

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jms/lib/
cp ../../connect/connect-jms-solace-source/sol-jms-10.6.4.jar ../../confluent-hub/confluentinc-kafka-connect-jms/lib/sol-jms-10.6.4.jar
cp ../../connect/connect-jms-solace-source/commons-lang-2.6.jar ../../confluent-hub/confluentinc-kafka-connect-jms/lib/commons-lang-2.6.jar
cd -
log "Generating a CA, a server certificate for solace and a truststore for connect"
mkdir -p ../../connect/connect-jms-solace-source/security
cd ../../connect/connect-jms-solace-source/security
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
playground container exec --container solace --command "bash -c \"/usr/sw/loads/currentload/bin/cli -A -s cliscripts/create_queue_cmd\""

# Setting message.timestamp.type=LogAppendTime otherwise we have CreateTime:0
playground topic create --topic source-messages --nb-partitions 1
playground topic alter --topic source-messages --add-config message.timestamp.type=LogAppendTime

log "Publish messages to the Solace queue using the REST endpoint"
for i in 1000 1001 1002
do
     curl -X POST -d "m1" http://localhost:9000/Queue/connector-quickstart -H "Content-Type: text/plain" -H "Solace-Message-ID: $i"
done

log "Checking that SMF over TLS (port 55443) presents the certificate signed by our CA"
openssl s_client -connect localhost:55443 -servername solace -CAfile ../../connect/connect-jms-solace-source/security/snakeoil-ca-1.crt < /dev/null 2>/dev/null | grep -E "subject=|Verify return code"

log "Creating Solace source connector (SMF over TLS, certificate validated with a truststore)"
playground connector create-or-update --connector jms-solace-source-ssl  << EOF
{
     "connector.class": "io.confluent.connect.jms.JmsSourceConnector",
     "tasks.max": "1",
     "kafka.topic": "source-messages",
     "java.naming.factory.initial": "com.solacesystems.jndi.SolJNDIInitialContextFactory",
     "java.naming.provider.url": "smfs://solace:55443",
     "Solace_JMS_SSL_ValidateCertificate": "true",
     "Solace_JMS_SSL_TrustStore": "/tmp/truststore.jks",
     "Solace_JMS_SSL_TrustStorePassword": "confluent",
     "Solace_JMS_SSL_TrustStoreFormat": "jks",
     "java.naming.security.principal": "admin",
     "java.naming.security.credentials": "admin",
     "connection.factory.name": "/jms/cf/default",
     "Solace_JMS_VPN": "default",
     "jms.destination.type": "queue",
     "jms.destination.name": "connector-quickstart",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1"
}
EOF

sleep 10

log "Verifying topic source-messages"
playground topic consume --topic source-messages --min-expected-messages 3 --timeout 60

sleep 5

log "Asserting that Solace queue connector-quickstart is empty after connector processing (commitRecord deletes the messages)"
playground mq wait --container solace --queue connector-quickstart --max-expected-messages 0 --max-wait 60


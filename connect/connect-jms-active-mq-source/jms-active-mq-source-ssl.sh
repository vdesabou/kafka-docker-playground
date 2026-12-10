#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "12.1.99"
then
     logwarn "minimal supported connector version is 12.2.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

cd ../../connect/connect-jms-active-mq-source
if [ ! -f ${DIR}/activemq-all-5.15.4.jar ]
then
     log "Downloading activemq-all-5.15.4.jar"
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/org/apache/activemq/activemq-all/5.15.4/activemq-all-5.15.4.jar
fi
cd -

cd ../../connect/connect-jms-active-mq-source

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jms/lib/
cp ../../connect/connect-jms-active-mq-source/activemq-all-5.15.4.jar ../../confluent-hub/confluentinc-kafka-connect-jms/lib/activemq-all-5.15.4.jar

cd ../../connect/connect-jms-active-mq-source/security
# keytool of the ActiveMQ image (Java 8) writes the key stores: ActiveMQ 5.15.9 cannot read the
# PKCS12 key store written by 'playground tools cert create' ("java.io.IOException: Invalid keystore format")
log "🔐 Generate keys and certificates used for SSL using rmohr/activemq:5.15.9 image"
docker run -u0 --rm -w /tmp -v $PWD:/tmp rmohr/activemq:5.15.9 bash -c "/tmp/certs-create.bash > /dev/null 2>&1 && chown -R $(id -u $USER):$(id -g $USER) /tmp/"
cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.ssl.yml"

log "Creating JMS ActiveMQ source connector, over TLS without client certificate"
playground connector create-or-update --connector jms-active-mq-source-ssl  << EOF
{
     "connector.class": "io.confluent.connect.jms.JmsSourceConnector",
     "tasks.max": "1",
     "kafka.topic": "MyKafkaTopicName",
     "java.naming.factory.initial": "org.apache.activemq.jndi.ActiveMQInitialContextFactory",
     "java.naming.provider.url": "ssl://activemq:61617",
     "java.naming.security.principal": "admin",
     "java.naming.security.credentials": "admin",
     "connection.factory.name": "ConnectionFactory",
     "jms.destination.name": "DEV.QUEUE.1",
     "jms.destination.type": "queue",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1"
}
EOF

sleep 5

log "Sending messages to DEV.QUEUE.1 JMS queue:"
playground mq put --container activemq --queue DEV.QUEUE.1 --message message

sleep 5

# the records only arrive if the TLS handshake on ssl://activemq:61617 succeeded: the broker has no
# plaintext fallback for that URL, and a worker without the trust store fails with
# "unable to find valid certification path to requested target"
log "Verify we have received the data in MyKafkaTopicName topic"
playground topic consume --topic MyKafkaTopicName --min-expected-messages 1 --timeout 60

sleep 5

log "Asserting that ActiveMQ queue DEV.QUEUE.1 is empty after connector processing (commitRecord deletes the messages)"
playground mq wait --container activemq --queue DEV.QUEUE.1 --max-expected-messages 0 --max-wait 60

#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.1.15"
then
     logwarn "minimal supported connector version is 2.1.16 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

cd ../../connect/connect-jms-active-mq-sink
if [ ! -f ${DIR}/activemq-all-5.15.4.jar ]
then
     log "Downloading activemq-all-5.15.4.jar"
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/org/apache/activemq/activemq-all/5.15.4/activemq-all-5.15.4.jar
fi
cd -

cd ../../connect/connect-jms-active-mq-sink

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jms-sink/lib/
cp ../../connect/connect-jms-active-mq-sink/activemq-all-5.15.4.jar ../../confluent-hub/confluentinc-kafka-connect-jms-sink/lib/activemq-all-5.15.4.jar

cd ../../connect/connect-jms-active-mq-sink/security
# keytool of the ActiveMQ image (Java 8) writes the key stores: ActiveMQ 5.15.9 cannot read the
# PKCS12 key store written by 'playground tools cert create' ("java.io.IOException: Invalid keystore format")
log "🔐 Generate keys and certificates used for SSL using rmohr/activemq:5.15.9 image"
docker run -u0 --rm -w /tmp -v $PWD:/tmp rmohr/activemq:5.15.9 bash -c "/tmp/certs-create.bash > /dev/null 2>&1 && chown -R $(id -u $USER):$(id -g $USER) /tmp/"
cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.ssl.yml"

log "Sending messages to topic sink-messages"
playground topic produce --topic sink-messages --nb-messages 1 << 'EOF'
This is my message
EOF

log "Creating JMS ActiveMQ sink connector, over TLS without client certificate"
playground connector create-or-update --connector jms-active-mq-sink-ssl  << EOF
{
     "connector.class": "io.confluent.connect.jms.JmsSinkConnector",
     "topics": "sink-messages",
     "java.naming.factory.initial": "org.apache.activemq.jndi.ActiveMQInitialContextFactory",
     "java.naming.provider.url": "ssl://activemq:61617",
     "java.naming.security.principal": "admin",
     "java.naming.security.credentials": "admin",
     "connection.factory.name": "ConnectionFactory",
     "jms.destination.type": "queue",
     "jms.destination.name": "DEV.QUEUE.1",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.license": "",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1"
}
EOF

sleep 5

# the message only arrives if the TLS handshake on ssl://activemq:61617 succeeded: the broker has no
# plaintext fallback for that URL, and a worker without the trust store fails with
# "unable to find valid certification path to requested target"
log "Get messages from DEV.QUEUE.1 JMS queue:"
playground mq get --container activemq --queue DEV.QUEUE.1 > /tmp/result.log  2>&1
cat /tmp/result.log
grep "This is my message" /tmp/result.log

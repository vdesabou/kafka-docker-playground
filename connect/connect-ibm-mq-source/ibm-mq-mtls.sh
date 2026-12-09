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

cd ../../connect/connect-ibm-mq-source
# IBM MQ classes for JMS and the JMS 2.0 api, from Maven Central
get_3rdparty_file "com.ibm.mq.allclient.jar"
get_3rdparty_file "jms.jar"
cd -

mkdir -p ../../connect/connect-ibm-mq-source/security
cd ../../connect/connect-ibm-mq-source/security
playground tools cert create --output-folder "$PWD" --container connect --container ibmmq
cd -


cd ../../connect/connect-ibm-mq-source

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-ibmmq/lib/
cp ../../connect/connect-ibm-mq-source/com.ibm.mq.allclient.jar ../../confluent-hub/confluentinc-kafka-connect-ibmmq/lib/com.ibm.mq.allclient.jar
cp ../../connect/connect-ibm-mq-source/jms.jar ../../confluent-hub/confluentinc-kafka-connect-ibmmq/lib/jms.jar
cd -
PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.mtls.yml"


log "Set the channel authentication to required so that both the server and client will need to provide a trusted certificate"
playground container exec --container ibmmq --command "runmqsc QM1" << EOF
ALTER CHANNEL(DEV.APP.SVRCONN) CHLTYPE(SVRCONN) SSLCAUTH(REQUIRED)
EXIT
EOF

log "Force our queue manager to pick up these changes"
playground container exec --container ibmmq --command "runmqsc QM1" << EOF
REFRESH SECURITY(*) TYPE(SSL)
EXIT
EOF

log "Verify TLS is active on IBM MQ: it should display SSLCIPH(ANY_TLS12) and SSLCAUTH(REQUIRED)"
playground container exec --container ibmmq --command "runmqsc QM1" << EOF
DISPLAY CHANNEL(DEV.APP.SVRCONN)
EOF

log "Creating IBM MQ source connector"
playground connector create-or-update --connector ibm-mq-source-mtls  << EOF
{
     "connector.class": "io.confluent.connect.ibm.mq.IbmMQSourceConnector",
     "kafka.topic": "MyKafkaTopicName",
     "mq.hostname": "ibmmq",
     "mq.port": "1414",
     "mq.transport.type": "client",
     "mq.queue.manager": "QM1",
     "mq.channel": "DEV.APP.SVRCONN",
     "mq.username": "",
     "mq.password": "",
     "max.retry.time": "10000",
     "jms.destination.name": "DEV.QUEUE.1",
     "jms.destination.type": "queue",
     "mq.tls.truststore.location": "/tmp/truststore.jks",
     "mq.tls.truststore.password": "confluent",
     "mq.tls.keystore.location": "/tmp/keystore.jks",
     "mq.tls.keystore.password": "confluent",
     "mq.ssl.cipher.suite":"TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256",
     "confluent.license": "",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1"
}
EOF

sleep 5

log "Sending messages to DEV.QUEUE.1 JMS queue:"
playground mq put --container ibmmq --queue DEV.QUEUE.1 << EOF
Message 1
Message 2

EOF

sleep 5

log "Verify we have received the data in MyKafkaTopicName topic"
playground topic consume --topic MyKafkaTopicName --min-expected-messages 2 --timeout 60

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

cd ../../connect/connect-ibm-mq-sink
# IBM MQ classes for JMS and the JMS 2.0 api, from Maven Central
get_3rdparty_file "com.ibm.mq.allclient.jar"
get_3rdparty_file "jms.jar"
cd -

cd ../../connect/connect-ibm-mq-sink

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-ibmmq-sink/lib/
cp ../../connect/connect-ibm-mq-sink/com.ibm.mq.allclient.jar ../../confluent-hub/confluentinc-kafka-connect-ibmmq-sink/lib/com.ibm.mq.allclient.jar
cp ../../connect/connect-ibm-mq-sink/jms.jar ../../confluent-hub/confluentinc-kafka-connect-ibmmq-sink/lib/jms.jar
cd -
PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"


log "Setup IBM MQ for EOS: queue KAFKA.OFFSETS.QUEUE"
# Create offset queue for EOS with exclusive mode enabled
playground container exec --container ibmmq --command "runmqsc QM1" << EOF
DEFINE QLOCAL(KAFKA.OFFSETS.QUEUE) DEFPSIST(YES) DEFSOPT(EXCL)
END
EOF

# Set appropriate permissions for the connector user to read, write and browse the offsets queue
playground container exec --container ibmmq --command "runmqsc QM1" << EOF
SET AUTHREC OBJTYPE(QUEUE) PROFILE('KAFKA.OFFSETS.QUEUE') PRINCIPAL('app') AUTHADD(GET,PUT,BROWSE,DSP,INQ)
END
EOF

log "Sending messages to topic sink-messages"
playground topic produce --topic sink-messages --nb-messages 1 << 'EOF'
This is my message
EOF

log "Creating IBM MQ sink connector"
playground connector create-or-update --connector ibm-mq-sink  << EOF
{
    "connector.class": "io.confluent.connect.jms.IbmMqSinkConnector",
    "topics": "sink-messages",
    "mq.hostname": "ibmmq",
    "mq.port": "1414",
    "mq.transport.type": "client",
    "mq.queue.manager": "QM1",
    "mq.channel": "DEV.APP.SVRCONN",
    "mq.username": "app",
    "mq.password": "passw0rd",
    "jms.destination.name": "DEV.QUEUE.1",
    "jms.destination.type": "queue",

    "exactly.once.enabled": "true",
    "mq.offsets.queue.name": "KAFKA.OFFSETS.QUEUE",
    
    "value.converter": "org.apache.kafka.connect.storage.StringConverter",
    "key.converter": "org.apache.kafka.connect.storage.StringConverter",
    "confluent.license": "",
    "confluent.topic.bootstrap.servers": "broker:9092",
    "confluent.topic.replication.factor": "1"
}
EOF

sleep 10

playground connector show-lag --max-wait 60

log "Verify message received in DEV.QUEUE.1 queue"
playground mq get --container ibmmq --queue DEV.QUEUE.1 > /tmp/result.log  2>&1
cat /tmp/result.log
grep "my message" /tmp/result.log


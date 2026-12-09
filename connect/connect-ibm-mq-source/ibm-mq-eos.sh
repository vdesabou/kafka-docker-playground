#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     logwarn "this test is not supported with cfk"
     exit 111
fi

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


cd ../../connect/connect-ibm-mq-source

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-ibmmq/lib/
cp ../../connect/connect-ibm-mq-source/com.ibm.mq.allclient.jar ../../confluent-hub/confluentinc-kafka-connect-ibmmq/lib/com.ibm.mq.allclient.jar
cp ../../connect/connect-ibm-mq-source/jms.jar ../../confluent-hub/confluentinc-kafka-connect-ibmmq/lib/jms.jar
cd -
PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.eos.yml"

log "Setup IBM MQ for EOS: topic and permissions"
playground container exec --container ibmmq --command "runmqsc QM1" << EOF
DEFINE TOPIC('MY.MQ.STATE.TOPIC') TOPICSTR('ibm-mq-source-state-topic')
EOF

playground container exec --container ibmmq --root --command "setmqaut -m QM1 -t topic -n MY.MQ.STATE.TOPIC -p app +sub +pub +dsp"
playground container exec --container ibmmq --root --command "setmqaut -m QM1 -t q -n SYSTEM.DEFAULT.MODEL.QUEUE -p app +get +dsp +inq"

playground container exec --container ibmmq --command "runmqsc QM1" << EOF
REFRESH SECURITY TYPE(AUTHSERV)
EOF

playground topic create --topic ibm-topic

log "Creating IBM MQ source connector"
playground connector create-or-update --connector ibm-mq-source-eos  << EOF
{
    "connector.class": "io.confluent.connect.ibm.mq.IbmMQSourceConnector",
    "kafka.topic": "ibm-topic",
    "mq.hostname": "ibmmq",
    "mq.port": "1414",
    "mq.transport.type": "client",
    "mq.queue.manager": "QM1",
    "mq.channel": "DEV.APP.SVRCONN",
    "mq.username": "app",
    "mq.password": "passw0rd",
    "max.retry.time": "10000",
    "jms.destination.name": "DEV.QUEUE.1",
    "jms.destination.type": "queue",

    "state.topic.name": "ibm-mq-source-state-topic",
    "transaction.boundary": "connector",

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

log "Verify we have received the data in ibm-topic topic using --isolation-level read_committed"
playground topic consume --topic ibm-topic --min-expected-messages 2 --timeout 60 --isolation-level read_committed

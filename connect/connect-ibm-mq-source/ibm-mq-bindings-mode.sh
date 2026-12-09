#!/bin/bash

set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     logwarn "this test is not supported with cfk"
     exit 111
fi

log "🔔 This example is using bindings mode, which means that the connector is running in the same container as IBM MQ, and is using local connection to connect to it"
logwarn "🔔 CP version is hardcoded to 8.1.0 and connnector version is hardcoded to 13.0.5 in the Dockerfile, if you want to use different versions, you will need to build your own image and update the docker-compose file accordingly"

cd ../../connect/connect-ibm-mq-source
# IBM MQ classes for JMS and the JMS 2.0 api, from Maven Central
get_3rdparty_file "com.ibm.mq.allclient.jar"
get_3rdparty_file "jms.jar"
cd -

# make sure control-center is not disabled
export ENABLE_CONTROL_CENTER=true

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.bindings-mode.yml" --wait-for-control-center

sleep 10

function wait_for_connect_to_start () {
     MAX_WAIT=150
     CUR_WAIT=0
     sleep 5
     set +e
     log "⌛ Waiting up to $MAX_WAIT seconds for connect to start"
     while [[ ! $(cat /tmp/out.txt) =~ "Finished starting connectors and tasks" ]]
     do
          sleep 10
          CUR_WAIT=$(( CUR_WAIT+10 ))
          if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]; then
               echo -e "\nERROR: The logs still show 'Finished starting connectors and tasks' after $MAX_WAIT seconds.\n"
               cat /tmp/out.txt
               exit 1
          fi
     done
     log "connect is ready !"
     set -e
}

log "Run connect worker manually"
playground container exec --container connect --command "/usr/bin/env -u KAFKA_DEBUG -u JAVA_DEBUG_OPTS KAFKA_OPTS='-Dcom.ibm.mq.jmqi.threadWaitTimeout=1 -Djava.library.path=/opt/mqm/java/lib64 -XX:-UseContainerSupport' /mnt/confluent/bin/connect-distributed /mnt/confluent/config/connect-distributed.properties" > /tmp/out.txt 2>&1 &

wait_for_connect_to_start

log "Creating IBM MQ source connector with bindings mode (mq.transport.type=bindings)"
playground connector create-or-update --connector ibm-mq-source-bindings << EOF
{
    "connector.class": "io.confluent.connect.ibm.mq.IbmMQSourceConnector",
    "kafka.topic": "MyKafkaTopicName",
    "mq.hostname": "localhost",
    "mq.port": "1414",
    "mq.transport.type": "bindings",
    "mq.queue.manager": "QM1",
    "mq.channel": "DEV.APP.SVRCONN",
    "mq.username": "app",
    "mq.password": "passw0rd",
    "max.retry.time": "10000",
    "jms.destination.name": "DEV.QUEUE.1",
    "jms.destination.type": "queue",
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
# playground topic consume does not work here: the connect image is the IBM MQ base image, without the kafka tools
# get-number-records runs in the broker container
nb_records=$(playground topic get-number-records --topic MyKafkaTopicName | tail -1)
log "MyKafkaTopicName contains $nb_records records"
if [ "$nb_records" -lt 2 ]
then
     logerror "❌ expected at least 2 records in MyKafkaTopicName, got $nb_records"
     exit 1
fi

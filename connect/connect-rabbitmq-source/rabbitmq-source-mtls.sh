#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "1.7.99"
then
     logwarn "minimal supported connector version is 1.8.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

mkdir -p ../../connect/connect-rabbitmq-source/security
cd ../../connect/connect-rabbitmq-source/security
playground tools cert create --output-folder "$PWD" --container connect --container rabbitmq
# RabbitMQ process runs as user 'rabbitmq'; ensure it can read mounted TLS key.
chmod 644 rabbitmq.key
cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.mtls.yml"

sleep 10

log "Enabling the rabbitmq_auth_mechanism_ssl plugin: it adds the EXTERNAL authentication mechanism, which takes the user name from the client certificate"
playground container exec --container rabbitmq --command "rabbitmq-plugins enable rabbitmq_auth_mechanism_ssl"

# the certificate of the connect container has CN=connect, and ssl_cert_login_from is set to common_name
# in ssl/rabbitmq-mtls.conf, so the user RabbitMQ looks for is named connect
log "Creating RabbitMQ user connect, the common name of the certificate of the connect container, and clearing its password: it can only log in with its certificate"
playground container exec --container rabbitmq --command "rabbitmqctl add_user connect $(openssl rand -hex 16)"
playground container exec --container rabbitmq --command "rabbitmqctl clear_password connect"
playground container exec --container rabbitmq --command "rabbitmqctl set_permissions -p / connect '.*' '.*' '.*'"

log "Send message to RabbitMQ in myqueue"
playground container exec --container rabbitmq-producer --command "bash -c \"python /producer.py myqueue 5\""

playground mq wait --container rabbitmq --queue myqueue --min-expected-messages 5

log "Creating RabbitMQ Source connector with mutual TLS and EXTERNAL authentication (no user name, no password)"
playground connector create-or-update --connector rabbitmq-source  << EOF
{
     "connector.class" : "io.confluent.connect.rabbitmq.RabbitMQSourceConnector",
     "tasks.max" : "1",
     "kafka.topic" : "rabbitmq",
     "rabbitmq.queue" : "myqueue",
     "rabbitmq.host" : "rabbitmq",
     "rabbitmq.port" : "5671",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1",
     "rabbitmq.security.protocol": "SSL",
     "rabbitmq.sasl.mechanism": "EXTERNAL",
     "rabbitmq.https.ssl.truststore.location": "/tmp/truststore.jks",
     "rabbitmq.https.ssl.truststore.password": "confluent",
     "rabbitmq.https.ssl.keystore.location": "/tmp/keystore.jks",
     "rabbitmq.https.ssl.keystore.password": "confluent"
}
EOF

sleep 5

log "Verify we have received the data in rabbitmq topic"
playground topic consume --topic rabbitmq --min-expected-messages 5 --timeout 60

log "Asserting that RabbitMQ queue is empty after connector processing (all messages acked and removed)"
playground mq wait --container rabbitmq --queue myqueue --max-expected-messages 0 --max-wait 60

log "The connection of the connector is authenticated with EXTERNAL, as user connect, from the subject of its certificate:"
playground container exec --container rabbitmq --command "rabbitmqctl list_connections user auth_mechanism ssl peer_cert_subject" > /tmp/result.log 2>&1
cat /tmp/result.log
grep "EXTERNAL" /tmp/result.log

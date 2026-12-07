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

mkdir -p ../../connect/connect-rabbitmq-sink/security
cd ../../connect/connect-rabbitmq-sink/security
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

log "Create RabbitMQ exchange, queue and binding"
playground container exec --container rabbitmq --command "rabbitmqadmin -u myuser -p mypassword -V / declare exchange name=exchange1 type=direct"
playground container exec --container rabbitmq --command "rabbitmqadmin -u myuser -p mypassword -V / declare queue name=queue1 durable=true"
playground container exec --container rabbitmq --command "rabbitmqadmin -u myuser -p mypassword -V / declare binding source=exchange1 destination=queue1 routing_key=rkey1"

log "Sending messages to topic rabbitmq-messages"
playground topic produce -t rabbitmq-messages --nb-messages 10 << 'EOF'
%g
EOF

log "Creating RabbitMQ Sink connector with mutual TLS and EXTERNAL authentication (no user name, no password)"
playground connector create-or-update --connector rabbitmq-sink  << EOF
{
     "connector.class" : "io.confluent.connect.rabbitmq.sink.RabbitMQSinkConnector",
     "tasks.max" : "1",
     "topics": "rabbitmq-messages",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.converters.ByteArrayConverter",
     "rabbitmq.queue" : "myqueue",
     "rabbitmq.host" : "rabbitmq",
     "rabbitmq.port" : "5671",
     "rabbitmq.exchange": "exchange1",
     "rabbitmq.routing.key": "rkey1",
     "rabbitmq.delivery.mode": "PERSISTENT",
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

playground connector show-lag --max-wait 60

log "Check messages received in RabbitMQ"
playground mq get --container rabbitmq --queue queue1 --max-messages 10 > /tmp/result.log  2>&1
cat /tmp/result.log
grep "rkey1" /tmp/result.log

log "The connection of the connector is authenticated with EXTERNAL, as user connect, from the subject of its certificate:"
playground container exec --container rabbitmq --command "rabbitmqctl list_connections user auth_mechanism ssl peer_cert_subject" > /tmp/connections.log 2>&1
cat /tmp/connections.log
grep "EXTERNAL" /tmp/connections.log

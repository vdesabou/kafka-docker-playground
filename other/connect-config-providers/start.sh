#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example sets config.providers on the connect worker with docker-compose.plaintext.yml: plaintext environment only"
    exit 111
fi

# the file read by DirectoryConfigProvider: the name of the file is the key, its content is the value,
# exactly like a Kubernetes secret mounted as a volume. Written here so that no secret is in the repository
mkdir -p ${DIR}/secrets
printf "password" > ${DIR}/secrets/http-basic-auth-password

# the connector plugin is installed by playground run (it finds the connector class in this script), the
# config provider is not a connector: it is installed here, in the same confluent-hub folder
log "🎱 Installing the HashiCorp Vault config provider confluentinc/csid-secrets-provider-vault from Confluent Hub"
install_command="docker run -u0 -i --rm -v ${DIR}/../../confluent-hub:/usr/share/confluent-hub-components ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} bash -c \"confluent-hub install --no-prompt confluentinc/csid-secrets-provider-vault:latest && chown -R $(id -u $USER):$(id -g $USER) /usr/share/confluent-hub-components\""
if ! install_connector_with_retry "$install_command"
then
    logerror "❌ failed to install confluentinc/csid-secrets-provider-vault"
    tail -100 /tmp/result.log
    exit 1
fi

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

log "Writing the secret in HashiCorp Vault, at secret/connect (KV v2)"
# the hashicorp/vault image is based on Alpine: no bash, --shell sh
playground container exec --container vault --shell sh --command "vault kv put secret/connect http-basic-auth-password=password"
playground container exec --container vault --shell sh --command "vault kv get secret/connect"

log "Sending 3 messages to each of the three topics"
for topic in http-messages-env http-messages-directory http-messages-vault
do
     playground topic produce -t $topic --nb-messages 3 << 'EOF'
%g
EOF
done

# the three connectors are identical except for the way connection.password is resolved. The HTTP service
# answers 401 when the password is wrong, so a message reaching it proves the reference was resolved
log "Creating the http-env connector: the password comes from an environment variable of the worker"
playground connector create-or-update --connector http-env  << EOF
{
     "topics": "http-messages-env",
     "tasks.max": "1",
     "connector.class": "io.confluent.connect.http.HttpSinkConnector",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1",
     "reporter.bootstrap.servers": "broker:9092",
     "reporter.error.topic.name": "error-responses-env",
     "reporter.error.topic.replication.factor": 1,
     "reporter.result.topic.name": "success-responses-env",
     "reporter.result.topic.replication.factor": 1,
     "http.api.url": "http://http-service-basic-auth:8080/api/messages",
     "auth.type": "BASIC",
     "connection.user": "admin",
     "connection.password": "\${env:HTTP_BASIC_AUTH_PASSWORD}"
}
EOF

log "Creating the http-directory connector: the password comes from the file /secrets/http-basic-auth-password"
playground connector create-or-update --connector http-directory  << EOF
{
     "topics": "http-messages-directory",
     "tasks.max": "1",
     "connector.class": "io.confluent.connect.http.HttpSinkConnector",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1",
     "reporter.bootstrap.servers": "broker:9092",
     "reporter.error.topic.name": "error-responses-directory",
     "reporter.error.topic.replication.factor": 1,
     "reporter.result.topic.name": "success-responses-directory",
     "reporter.result.topic.replication.factor": 1,
     "http.api.url": "http://http-service-basic-auth:8080/api/messages",
     "auth.type": "BASIC",
     "connection.user": "admin",
     "connection.password": "\${directory:/secrets:http-basic-auth-password}"
}
EOF

log "Creating the http-vault connector: the password comes from HashiCorp Vault"
playground connector create-or-update --connector http-vault  << EOF
{
     "topics": "http-messages-vault",
     "tasks.max": "1",
     "connector.class": "io.confluent.connect.http.HttpSinkConnector",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1",
     "reporter.bootstrap.servers": "broker:9092",
     "reporter.error.topic.name": "error-responses-vault",
     "reporter.error.topic.replication.factor": 1,
     "reporter.result.topic.name": "success-responses-vault",
     "reporter.result.topic.replication.factor": 1,
     "http.api.url": "http://http-service-basic-auth:8080/api/messages",
     "auth.type": "BASIC",
     "connection.user": "admin",
     "connection.password": "\${vault:secret/connect:http-basic-auth-password}"
}
EOF

sleep 15

log "The configuration kept by the worker still holds the references, not the secrets:"
for connector in http-env http-directory http-vault
do
     playground connector show-config --connector $connector | grep -E "env:|directory:|vault:"
done

log "The 9 messages reached the HTTP endpoint, so the three references resolved to the right password"
curl -s admin:password@localhost:9083/api/messages | jq '. | length' > /tmp/result.log 2>&1
cat /tmp/result.log
nb_messages=$(cat /tmp/result.log)
if [ "$nb_messages" -lt 9 ]
then
     logerror "❌ expected at least 9 messages in the HTTP endpoint, got $nb_messages"
     exit 1
fi

log "The secret never appears in the Kafka Connect REST API: it is resolved in memory, each time the task is started"

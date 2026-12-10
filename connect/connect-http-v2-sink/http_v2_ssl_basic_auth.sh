#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"

if [ -z "$CONNECTOR_ZIP" ]
then
    HTTP_V2_CONNECTOR_ZIP="confluentinc-kafka-connect-http-v2-0.1.0-rc-acd8307-cloud.zip"
    export CONNECTOR_ZIP="$PWD/$HTTP_V2_CONNECTOR_ZIP"
fi

source ${DIR}/../../scripts/cli/src/lib/utils_function.sh

if [ ! -z "$HTTP_V2_CONNECTOR_ZIP" ]
then
    get_3rdparty_file "$HTTP_V2_CONNECTOR_ZIP"

    if [ ! -f ${PWD}/$HTTP_V2_CONNECTOR_ZIP ]
    then
        logerror "ERROR: ${PWD}/$HTTP_V2_CONNECTOR_ZIP is missing. You must be a Confluent Employee to run this example !"
        exit 1
    fi
fi

source ${DIR}/../../scripts/utils.sh

cd ../../connect/connect-http-v2-sink/
if [ ! -f jcl-over-slf4j-2.0.7.jar ]
then
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/org/slf4j/jcl-over-slf4j/2.0.7/jcl-over-slf4j-2.0.7.jar
fi
cd -


cd ../../connect/connect-http-v2-sink

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-http-v2/lib/
cp ../../connect/connect-http-v2-sink/jcl-over-slf4j-2.0.7.jar ../../confluent-hub/confluentinc-kafka-connect-http-v2/lib/jcl-over-slf4j-2.0.7.jar
cd -
PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.ssl.basic.auth.yml"


log "Sending messages to topic http-messages"
playground topic produce -t http-messages --nb-messages 10 << 'EOF'
{
    "_meta": {
        "topic": "",
        "key": "",
        "relationships": []
    },
    "id": "iteration.index",
    "name": "faker.internet.userName()",
    "email": "faker.internet.exampleEmail()",
    "city": "faker.location.city()"
}
EOF

playground debug log-level set --package "org.apache.http" --level TRACE

log "Creating http-sink connector with basic authentication over HTTPS"
playground connector create-or-update --connector http-sink-ssl-basic-auth  << EOF
{
    "tasks.max": "1",

    "confluent.topic.bootstrap.servers": "broker:9092",
    "confluent.topic.replication.factor": "1",
    "reporter.bootstrap.servers": "broker:9092",
    "reporter.error.topic.name": "error-responses",
    "reporter.error.topic.replication.factor": 1,
    "reporter.result.topic.name": "success-responses",
    "reporter.result.topic.replication.factor": 1,
    "reporter.result.topic.value.format": "string",

    "value.converter":"org.apache.kafka.connect.json.JsonConverter",
    "value.converter.schemas.enable":"false",

    "connector.class": "io.confluent.connect.http.sink.GenericHttpSinkConnector",
    "topics": "http-messages",

    "http.api.base.url": "https://http-service-ssl-basic-auth:8443",
    "auth.type": "BASIC",
    "connection.user": "admin",
    "connection.password": "password",

    "https.ssl.enabled": "true",
    "https.ssl.truststore.location": "/tmp/truststore.http-service-ssl-basic-auth.jks",
    "https.ssl.truststore.password": "confluent",
    "https.ssl.protocol": "TLSv1.2",

    "connection.disallow.local.ips": "false",
    "connection.disallow.private.ips": "false",

    "behavior.on.error": "FAIL",
    "apis.num": "1",
    "api1.http.api.path": "/api/messages",
    "api1.topics": "http-messages",
    "api1.http.request.method": "POST",
    "api1.request.body.format" : "JSON",
    "api1.http.request.headers": "Content-Type: application/json",
    "api1.test.api": "false"
}
EOF

log "Check the success-responses topic"
playground topic consume --topic success-responses --min-expected-messages 10 --timeout 60

log "Confirm that the data was sent to the HTTP endpoint"
curl -s --tlsv1.2 --cacert ../../connect/connect-http-sink/security/snakeoil-ca-1.crt https://admin:password@localhost:8443/api/messages | jq . > /tmp/result.log  2>&1
cat /tmp/result.log
grep "10" /tmp/result.log

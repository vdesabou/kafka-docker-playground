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

cd ../../connect/connect-http-v2-source/
if [ ! -f jcl-over-slf4j-2.0.7.jar ]
then
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/org/slf4j/jcl-over-slf4j/2.0.7/jcl-over-slf4j-2.0.7.jar
fi
cd -


cd ../../connect/connect-http-v2-source

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-http-v2/lib/
cp ../../connect/connect-http-v2-source/jcl-over-slf4j-2.0.7.jar ../../confluent-hub/confluentinc-kafka-connect-http-v2/lib/jcl-over-slf4j-2.0.7.jar
cd -
PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.mtls.yml"

playground debug log-level set --package "org.apache.http" --level TRACE

log "Send a message to the HTTP server"
curl -s -X PUT \
     -H "Content-Type: application/json" \
     --data '{"test":"value"}' \
     --tlsv1.2 --cert ../../connect/connect-http-sink/security/http-service-mtls-auth.certificate.pem --key ../../connect/connect-http-sink/security/http-service-mtls-auth.key --cacert ../../connect/connect-http-sink/security/snakeoil-ca-1.crt \
     https://localhost:8643/api/messages | jq .

log "Creating http-source connector (mtls)"
playground connector create-or-update --connector http-source-mtls  << EOF
{
    "tasks.max": "1",
    "connector.class": "io.confluent.connect.http.source.GenericHttpSourceConnector",

    "http.api.base.url": "https://http-service-mtls-auth:8443",
    "auth.type": "NONE",
    "https.ssl.enabled": "true",
    "https.ssl.truststore.location": "/tmp/truststore.http-service-mtls-auth.jks",
    "https.ssl.truststore.password": "confluent",
    "https.ssl.keystore.location": "/tmp/keystore.http-service-mtls-auth.jks",
    "https.ssl.keystore.type": "JKS",
    "https.ssl.keystore.password": "confluent",
    "https.ssl.key.password": "confluent",
    "https.ssl.protocol": "TLSv1.2",

    "connection.disallow.local.ips": "false",
    "connection.disallow.private.ips": "false",

    "apis.num": "1",
    "api1.http.api.path": "/api/messages",
    "api1.topics": "http-source-topic-v2",
    "api1.http.request.headers": "Content-Type: application/json",
    "api1.test.api": "false",
    "api1.http.offset.mode": "SIMPLE_INCREMENTING",
    "api1.http.initial.offset": "0",

    "reporter.bootstrap.servers": "broker:9092",
    "reporter.error.topic.name": "error-responses",
    "reporter.error.topic.replication.factor": 1,
    "reporter.result.topic.name": "success-responses",
    "reporter.result.topic.replication.factor": 1,
    "reporter.result.topic.value.format": "string"
}
EOF

log "Verify we have received the data in http-source-topic-v2 topic"
playground topic consume --topic http-source-topic-v2 --min-expected-messages 1 --timeout 60

#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the Google connector is not on Confluent Hub: the jars copied into confluent-hub/ are mounted by docker, but the CFK
# environment only builds its Connect image from Confluent Hub plugins (CONNECT_PLUGIN_PATH entries <owner>-<name>)
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     logwarn "this test is not supported with cfk"
     exit 111
fi

if [ -z "$GCP_PROJECT" ]
then
     logerror "GCP_PROJECT is not set. Export it as environment variable or pass it as argument"
     exit 1
fi

cd ../../connect/connect-gcp-google-pubsub-source

if [ ! -f ${DIR}/pubsub-group-kafka-connector-1.3.3.jar ]
then
     wget -q https://repo1.maven.org/maven2/com/google/cloud/pubsub-group-kafka-connector/1.3.3/pubsub-group-kafka-connector-1.3.3.jar
fi

if [ ! -f ${DIR}/grpc-netty-1.75.0.jar ]
then
     wget -q https://repo1.maven.org/maven2/io/grpc/grpc-netty/1.75.0/grpc-netty-1.75.0.jar
fi

if [ ! -f ${DIR}/grpc-rls-1.75.0.jar ]
then
     wget -q https://repo1.maven.org/maven2/io/grpc/grpc-rls/1.75.0/grpc-rls-1.75.0.jar
fi

GCP_KEYFILE="${PWD}/keyfile.json"
if [ ! -f ${GCP_KEYFILE} ] && [ -z "$GCP_KEYFILE_CONTENT" ]
then
     logerror "❌ either the file ${GCP_KEYFILE} is not present or environment variable GCP_KEYFILE_CONTENT is not set!"
     exit 1
else
    if [ -f ${GCP_KEYFILE} ]
    then
        GCP_KEYFILE_CONTENT=$(cat keyfile.json | jq -aRs . | sed 's/^"//' | sed 's/"$//')
    else
        log "Creating ${GCP_KEYFILE} based on environment variable GCP_KEYFILE_CONTENT"
        echo -e "$GCP_KEYFILE_CONTENT" | sed 's/\\"/"/g' > ${GCP_KEYFILE}
    fi
fi
cd -

cd ../../connect/connect-gcp-google-pubsub-source

# Copy JAR files to confluent-hub for GCP pubsub connector
mkdir -p ../../confluent-hub/pubsub-group-kafka-connector/
[ -f pubsub-group-kafka-connector-1.3.3.jar ] && cp pubsub-group-kafka-connector-1.3.3.jar ../../confluent-hub/pubsub-group-kafka-connector/
[ -f grpc-netty-1.75.0.jar ] && cp grpc-netty-1.75.0.jar ../../confluent-hub/pubsub-group-kafka-connector/
[ -f grpc-rls-1.75.0.jar ] && cp grpc-rls-1.75.0.jar ../../confluent-hub/pubsub-group-kafka-connector/

cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

log "Doing gsutil authentication"
set +e
docker rm -f gcloud-config
set -e
docker run -i -v ${GCP_KEYFILE}:/tmp/keyfile.json --name gcloud-config google/cloud-sdk:latest gcloud auth activate-service-account --project ${GCP_PROJECT} --key-file /tmp/keyfile.json

if [ ! -z "$TAG" ]
then
     SUFFIX="$TAG"
else
     SUFFIX="$GITHUB_RUN_NUMBER"
fi
# unique per environment, see cloud_resource_environment_id
SUFFIX="${SUFFIX}-$(cloud_resource_environment_id)"

GCP_PUB_SUB_TOPIC="topic-1-g-$SUFFIX"
GCP_PUB_SUB_SUBSCRIPTION="subscription-1-g-$SUFFIX"

# cleanup if required
set +e
log "Delete topic $GCP_PUB_SUB_TOPIC and subscription $GCP_PUB_SUB_SUBSCRIPTION, if required"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud pubsub --project ${GCP_PROJECT} topics delete $GCP_PUB_SUB_TOPIC
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud pubsub --project ${GCP_PROJECT} subscriptions delete $GCP_PUB_SUB_SUBSCRIPTION
set -e

log "Create a Pub/Sub topic called $GCP_PUB_SUB_TOPIC"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud pubsub --project ${GCP_PROJECT} topics create $GCP_PUB_SUB_TOPIC --labels=cflt_managed_by=user,cflt_managed_id="$USER"

log "Create a Pub/Sub subscription called $GCP_PUB_SUB_SUBSCRIPTION"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud pubsub --project ${GCP_PROJECT} subscriptions create --topic $GCP_PUB_SUB_TOPIC $GCP_PUB_SUB_SUBSCRIPTION --ack-deadline 60 --labels=cflt_managed_by=user,cflt_managed_id="$USER"

function cleanup_cloud_resources {
    set +e
    log "Delete GCP PubSub topic $GCP_PUB_SUB_TOPIC and subscription $GCP_PUB_SUB_SUBSCRIPTION"
    check_if_continue_before_cleanup
    docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud pubsub --project ${GCP_PROJECT} topics delete $GCP_PUB_SUB_TOPIC
    docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud pubsub --project ${GCP_PROJECT} subscriptions delete $GCP_PUB_SUB_SUBSCRIPTION

    docker rm -f gcloud-config
}
trap cleanup_cloud_resources EXIT

log "Publish three messages to $GCP_PUB_SUB_TOPIC"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud pubsub --project ${GCP_PROJECT} topics publish $GCP_PUB_SUB_TOPIC --message "Peter"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud pubsub --project ${GCP_PROJECT} topics publish $GCP_PUB_SUB_TOPIC --message "Megan"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud pubsub --project ${GCP_PROJECT} topics publish $GCP_PUB_SUB_TOPIC --message "Erin"

sleep 10

log "Creating Google Cloud Pub/Sub Group Kafka Source connector"
playground connector create-or-update --connector pubsub-source  << EOF
{
     "connector.class" : "com.google.pubsub.kafka.source.CloudPubSubSourceConnector",
     "tasks.max" : "1",
     "kafka.topic" : "pubsub-topic",
     "cps.project" : "$GCP_PROJECT",
     "cps.topic" : "$GCP_PUB_SUB_TOPIC",
     "cps.subscription" : "$GCP_PUB_SUB_SUBSCRIPTION",
     "gcp.credentials.file.path" : "/tmp/keyfile.json",
     "errors.tolerance": "all",
     "errors.log.enable": "true",
     "errors.log.include.messages": "true"
}
EOF

sleep 20

log "Verify messages are in topic pubsub-topic"
playground topic consume --topic pubsub-topic --min-expected-messages 1 --timeout 60
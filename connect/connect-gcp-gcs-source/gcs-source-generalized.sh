#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.0.99"; then
    # skipped
    logwarn "skipped as it requires connector version 2.1.0"
    exit 111
fi

if ! version_gt $TAG_BASE "5.9.99" && version_gt $CONNECTOR_TAG "1.9.9"
then
    logwarn "connector version >= 2.0.0 do not support CP versions < 6.0.0"
    exit 111
fi

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.6.15"
then
     logwarn "minimal supported connector version is 2.6.16 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

handle_gcp_credentials
# gcs.credentials.path only accepts a service account key: with ADC, a gcs.credentials.provider.class
# returning your ADC (custom code, not supported by Confluent) is used instead
gcp_connector_credentials_config gcs confluentinc-kafka-connect-gcs-source:2.6.4

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.generalized.yml"

# unique per environment, see cloud_resource_environment_id
GCS_BUCKET_NAME=kafka-docker-playground-bucket-${USER}${GITHUB_RUN_NUMBER}${TAG_BASE}$(cloud_resource_environment_id)
GCS_BUCKET_NAME=${GCS_BUCKET_NAME//[-.]/}
GCS_BUCKET_REGION=${GCS_BUCKET_REGION:-${1:-europe-west2}}

log "Doing gcloud authentication"
gcp_gcloud_config_container

log "Creating bucket name <$GCS_BUCKET_NAME>, if required"
set +e
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud storage buckets create gs://$GCS_BUCKET_NAME --project=${GCP_PROJECT} --location=$GCS_BUCKET_REGION
set -e

log "Setting labels on bucket <$GCS_BUCKET_NAME>"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud storage buckets update gs://$GCS_BUCKET_NAME --update-labels=cflt_managed_by=user,cflt_managed_id="$USER"

log "Removing existing objects in GCS, if applicable"
set +e
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud storage rm gs://$GCS_BUCKET_NAME/topics/gcs-topic/** --recursive
# files left by 'playground connector benchmark' would be read again
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud storage rm gs://$GCS_BUCKET_NAME/quickstart/** --recursive
set -e

log "Copy generalized.quickstart.json to bucket $GCS_BUCKET_NAME/quickstart"
docker run -i -v ${PWD}:/tmp/ --volumes-from gcloud-config google/cloud-sdk:latest gcloud storage cp /tmp/generalized.quickstart.json gs://$GCS_BUCKET_NAME/quickstart/generalized.quickstart.json

log "Creating Generalized GCS Source connector"
playground connector create-or-update --connector gcs-source  << EOF
{
    "connector.class": "io.confluent.connect.gcs.GcsSourceConnector",
    "gcs.bucket.name" : "$GCS_BUCKET_NAME",
    $GCP_CONNECTOR_CREDENTIALS_CONFIG,
    "format.class": "io.confluent.connect.gcs.format.json.JsonFormat",
    "value.converter": "org.apache.kafka.connect.json.JsonConverter",
    "value.converter.schemas.enable": "false",
    "mode": "GENERIC",
    "topics.dir": "quickstart",
    "topic.regex.list": "quick-start-topic:.*",
    "tasks.max" : "1",
    "confluent.topic.bootstrap.servers" : "broker:9092",
    "confluent.topic.replication.factor" : "1",
    "errors.tolerance": "all",
    "errors.log.enable": "true",
    "errors.log.include.messages": "true"
}
EOF

sleep 10

log "Verify messages are in topic quick-start-topic"
playground topic consume --topic quick-start-topic --min-expected-messages 9 --timeout 60

# null    {"f1":"value1"}
# null    {"f1":"value2"}
# null    {"f1":"value3"}
# null    {"f1":"value4"}
# null    {"f1":"value5"}
# null    {"f1":"value6"}
# null    {"f1":"value7"}
# null    {"f1":"value8"}
# null    {"f1":"value9"}

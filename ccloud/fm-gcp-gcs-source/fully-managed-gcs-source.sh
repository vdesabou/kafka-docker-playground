#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the connector authenticates with a Confluent Cloud provider integration (service account impersonation),
# or with a service account key if one is set
export GCP_KEYS_NOT_IN_CONNECTOR=true
handle_gcp_credentials

GCS_BUCKET_NAME=kafka-docker-playground-bucket-${USER}${GITHUB_RUN_NUMBER}${TAG_BASE}
GCS_BUCKET_NAME=${GCS_BUCKET_NAME//[-.]/}
GCS_BUCKET_REGION=${GCS_BUCKET_REGION:-${1:-europe-west2}}

bootstrap_ccloud_environment "gcp" "$GCS_BUCKET_REGION"

set +e
playground topic delete --topic quick-start-topic
sleep 3
playground topic create --topic quick-start-topic --nb-partitions 1
set -e

gcp_gcloud_config_container

log "Creating bucket name <$GCS_BUCKET_NAME>, if required"
set +e
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud storage buckets create gs://$GCS_BUCKET_NAME --project=$GCP_PROJECT --location=$GCS_BUCKET_REGION
set -e

log "Setting labels on bucket <$GCS_BUCKET_NAME>"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud storage buckets update gs://$GCS_BUCKET_NAME --update-labels=cflt_managed_by=user,cflt_managed_id="$USER"

log "Removing existing objects in GCS, if applicable"
set +e
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud storage rm gs://$GCS_BUCKET_NAME/topics/gcs-topic/** --recursive
set -e

log "Copy generalized.quickstart.json to bucket $GCS_BUCKET_NAME/quickstart"
docker run -i -v ${PWD}:/tmp/ --volumes-from gcloud-config google/cloud-sdk:latest gcloud storage cp /tmp/generalized.quickstart.json gs://$GCS_BUCKET_NAME/quickstart/generalized.quickstart.json

ccloud_gcp_connector_auth "gcs.credentials.json"

connector_name="GcsSource_$USER"
set +e
playground connector delete --connector $connector_name > /dev/null 2>&1
set -e

log "Creating fully managed connector"
playground connector create-or-update --connector $connector_name << EOF
{
    "connector.class": "GcsSource",
    "name": "$connector_name",
    "kafka.auth.mode": "KAFKA_API_KEY",
    "kafka.api.key": "$CLOUD_KEY",
    "kafka.api.secret": "$CLOUD_SECRET",
    "topics.dir": "quickstart",
    "topic.regex.list": "quick-start-topic:.*",
    $GCP_CONNECTOR_AUTH_CONFIG,
    "gcs.bucket.name" : "$GCS_BUCKET_NAME",
    "input.data.format": "JSON",
    "output.data.format": "JSON",
    "tasks.max" : "1"
}
EOF
wait_for_ccloud_connector_up $connector_name 180

sleep 10

log "Verify messages are in topic quick-start-topic"
playground topic consume --topic quick-start-topic --min-expected-messages 9 --timeout 60


log "Do you want to delete the fully managed connector $connector_name ?"
check_if_continue

playground connector delete --connector $connector_name

docker rm -f gcloud-config
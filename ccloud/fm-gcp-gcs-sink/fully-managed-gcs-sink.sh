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
playground topic delete --topic gcs-topic
sleep 3
playground topic create --topic gcs-topic --nb-partitions 1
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

log "Sending messages to topic gcs-topic"
playground topic produce -t gcs-topic --nb-messages 1000 --forced-value '{"f1":"value%g"}' << 'EOF'
{
  "type": "record",
  "name": "myrecord",
  "fields": [
    {
      "name": "f1",
      "type": "string"
    }
  ]
}
EOF

ccloud_gcp_connector_auth "gcs.credentials.config"

connector_name="GcsSink_$USER"
set +e
playground connector delete --connector $connector_name > /dev/null 2>&1
set -e

log "Creating fully managed connector"
playground connector create-or-update --connector $connector_name << EOF
{
  "connector.class": "GcsSink",
  "name": "$connector_name",
  "kafka.auth.mode": "KAFKA_API_KEY",
  "kafka.api.key": "$CLOUD_KEY",
  "kafka.api.secret": "$CLOUD_SECRET",
  "topics": "gcs-topic",
  $GCP_CONNECTOR_AUTH_CONFIG,
  "gcs.bucket.name" : "$GCS_BUCKET_NAME",
  "input.data.format" : "AVRO",
  "output.data.format" : "AVRO",
  "time.interval" : "HOURLY",
  "flush.size": "1000",
  "tasks.max" : "1"
}
EOF
wait_for_ccloud_connector_up $connector_name 180


sleep 10

log "Listing objects of in GCS"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud storage ls gs://$GCS_BUCKET_NAME/topics/gcs-topic/** --recursive

log "Getting one of the avro files locally and displaying content with avro-tools"
docker run -i --volumes-from gcloud-config -v ${PLAYGROUND_HOST_TMP_DIR}:/tmp/ google/cloud-sdk:latest gcloud storage cp gs://$GCS_BUCKET_NAME/topics/gcs-topic/*/*/*/*/gcs-topic+0+0000000000.avro /tmp/gcs-topic+0+0000000000.avro

playground  tools read-avro-file --file /tmp/gcs-topic+0+0000000000.avro

log "Do you want to delete the fully managed connector $connector_name ?"
check_if_continue

playground connector delete --connector $connector_name

docker rm -f gcloud-config
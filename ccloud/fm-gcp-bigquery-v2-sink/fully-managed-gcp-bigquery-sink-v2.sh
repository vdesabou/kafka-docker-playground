#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the connector authenticates with a Confluent Cloud provider integration (service account impersonation),
# or with a service account key if one is set
export GCP_KEYS_NOT_IN_CONNECTOR=true
handle_gcp_credentials

bootstrap_ccloud_environment "gcp" "${GCP_CLUSTER_REGION:-europe-west2}"



DATASET=pg${USER}fmds${GITHUB_RUN_NUMBER}${TAG_BASE}
DATASET=${DATASET//[-._]/}

gcp_gcloud_config_container

set +e
log "Drop dataset $DATASET, this might fail"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" rm -r -f -d "$DATASET"
sleep 1
# https://github.com/GoogleCloudPlatform/terraform-google-secured-data-warehouse/issues/35
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" rm -r -f -d "$DATASET"
set -e

log "Create dataset $GCP_PROJECT.$DATASET"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" mk --dataset --label cflt_managed_by:user --label cflt_managed_id:"$USER" --description "used by playground" "$DATASET"

function cleanup_cloud_resources {
  log "Drop GCP BigQuery dataset $DATASET"
  check_if_continue_before_cleanup
  docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" rm -r -f -d "$DATASET"
  docker rm -f gcloud-config
}
trap cleanup_cloud_resources EXIT

log "Creating bqtopic topic in Confluent Cloud"
set +e
playground topic delete --topic bqtopic
sleep 2
playground topic create --topic bqtopic
set -e

log "Sending messages to topic bqtopic"
playground topic produce -t bqtopic --nb-messages 10 --forced-value '{"f1":"value%g"}' << 'EOF'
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

ccloud_gcp_connector_auth "keyfile"

connector_name="BigQueryStorageSink_$USER"
set +e
playground connector delete --connector $connector_name > /dev/null 2>&1
set -e

log "Creating fully managed connector"
playground connector create-or-update --connector $connector_name << EOF
{
  "connector.class": "BigQueryStorageSink",
  "name": "$connector_name",
  "kafka.auth.mode": "KAFKA_API_KEY",
  "kafka.api.key": "$CLOUD_KEY",
  "kafka.api.secret": "$CLOUD_SECRET",
  "topics": "bqtopic",
  $GCP_CONNECTOR_AUTH_CONFIG,
  "project" : "$GCP_PROJECT",
  "datasets" : "$DATASET",
  "input.data.format" : "AVRO",
  "auto.create.tables" : "NON-PARTITIONED",
  "sanitize.topics" : "true",
  "ingestion.mode" : "STREAMING",
  "sanitize.field.names" : "true",
  "tasks.max" : "1"
}
EOF
wait_for_ccloud_connector_up $connector_name 180

log "Sleeping 60 seconds"
sleep 60

log "Verify data is in GCP BigQuery:"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" query "SELECT * FROM $DATASET.bqtopic;" > /tmp/result.log  2>&1
cat /tmp/result.log
grep "value1" /tmp/result.log

log "Do you want to delete the fully managed connector $connector_name ?"
check_if_continue

playground connector delete --connector $connector_name
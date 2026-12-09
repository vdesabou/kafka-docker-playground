#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.4.99"
then
     logwarn "minimal supported connector version is 2.5.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

handle_gcp_credentials

# unique per environment, see cloud_resource_environment_id
DATASET=pg${USER}ds${GITHUB_RUN_NUMBER}${TAG_BASE}$(cloud_resource_environment_id)
DATASET=${DATASET//[-._]/}

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

log "Doing gsutil authentication"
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

if [ "$GCP_CREDENTIALS_MODE" == "adc" ]
then
  # the connector reads GOOGLE_APPLICATION_CREDENTIALS (docker-compose.plaintext.yml): your gcloud login, no key
  BIGQUERY_CREDENTIALS_CONFIG='"keySource" : "APPLICATION_DEFAULT"'
else
  BIGQUERY_CREDENTIALS_CONFIG='"keyfile" : "/tmp/keyfile.json"'
fi

log "Creating GCP BigQuery Sink connector"
playground connector create-or-update --connector gcp-bigquery-sink  << EOF
{
    "connector.class": "com.wepay.kafka.connect.bigquery.BigQuerySinkConnector",
    "tasks.max" : "1",
    "topics" : "products",
    "sanitizeTopics" : "true",
    "autoCreateTables" : "true",
    "defaultDataset" : "$DATASET",
    "project" : "$GCP_PROJECT",
    $BIGQUERY_CREDENTIALS_CONFIG
}
EOF


log "Sending messages to topic products"
playground topic produce -t products --nb-messages 2 << 'EOF'
{
  "type": "record",
  "name": "myrecord",
  "fields": [
    {
      "name": "name",
      "type": "string"
    },
    {
      "name": "price",
      "type": "float"
    },
    {
      "name": "quantity",
      "type": "int"
    }
  ]
}
EOF

playground topic produce -t products --nb-messages 1 --forced-value '{"name": "notebooks", "price": 1.99, "quantity": 5}' << 'EOF'
{
  "type": "record",
  "name": "myrecord",
  "fields": [
    {
      "name": "name",
      "type": "string"
    },
    {
      "name": "price",
      "type": "float"
    },
    {
      "name": "quantity",
      "type": "int"
    }
  ]
}
EOF

# the last record can land in BigQuery well after the first ones (#10050): poll instead of a fixed sleep
log "Verify data is in GCP BigQuery (up to 300 seconds):"
for i in $(seq 1 20)
do
  docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" query "SELECT * FROM $DATASET.products;" > /tmp/result.log  2>&1 || true
  if grep -q "notebooks" /tmp/result.log
  then
    break
  fi
  log "notebooks is not in table $DATASET.products yet, retrying in 15 seconds ($i/20)"
  sleep 15
done
cat /tmp/result.log
grep "notebooks" /tmp/result.log
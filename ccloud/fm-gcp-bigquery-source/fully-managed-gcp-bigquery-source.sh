#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the connector authenticates with a Confluent Cloud provider integration (service account impersonation),
# or with a service account key if one is set
export GCP_KEYS_NOT_IN_CONNECTOR=true
handle_gcp_credentials

# the dataset must be in US: with timestamp/incrementing modes, the connector validates the offset columns
# using JDBC DatabaseMetaData.getPrimaryKeys(), which ignores bigquery.query.location and always runs in US
# (Not found: Dataset <project>:<dataset> was not found in location US)
GCP_BIGQUERY_LOCATION=US

bootstrap_ccloud_environment "gcp" "${GCP_CLUSTER_REGION:-europe-west2}"

DATASET=pg${USER}fmsrcds${GITHUB_RUN_NUMBER}${TAG_BASE}
DATASET=${DATASET//[-._]/}

gcp_gcloud_config_container

set +e
log "Drop dataset $DATASET, this might fail"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" rm -r -f -d "$DATASET"
sleep 1
# https://github.com/GoogleCloudPlatform/terraform-google-secured-data-warehouse/issues/35
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" rm -r -f -d "$DATASET"
set -e

log "Create dataset $GCP_PROJECT.$DATASET in location $GCP_BIGQUERY_LOCATION"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" --location "$GCP_BIGQUERY_LOCATION" mk --dataset --label cflt_managed_by:user --label cflt_managed_id:"$USER" --description "used by playground" "$DATASET"

function cleanup_cloud_resources {
  set +e
  log "Drop GCP BigQuery dataset $DATASET"
  check_if_continue_before_cleanup
  docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" rm -r -f -d "$DATASET"
  docker rm -f gcloud-config
}
trap cleanup_cloud_resources EXIT

log "Create table $GCP_PROJECT:$DATASET.customers"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" mk --table --description "customers table" $GCP_PROJECT:$DATASET.customers id:INTEGER,first_name:STRING,last_name:STRING,email:STRING,updated_at:TIMESTAMP

log "Insert 2 rows"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" query --nouse_legacy_sql "INSERT INTO $DATASET.customers(id,first_name,last_name,email,updated_at) VALUES (1,'Sally','Thomas','sally.thomas@acme.com',CURRENT_TIMESTAMP()),(2,'George','Bailey','gbailey@foobar.com',CURRENT_TIMESTAMP());"

ccloud_gcp_connector_auth "bigquery.credentials.json"

connector_name="BigQuerySource_$USER"
set +e
playground connector delete --connector $connector_name > /dev/null 2>&1
set -e

log "Creating fully managed connector"
playground connector create-or-update --connector $connector_name << EOF
{
  "connector.class": "BigQuerySource",
  "name": "$connector_name",
  "kafka.auth.mode": "KAFKA_API_KEY",
  "kafka.api.key": "$CLOUD_KEY",
  "kafka.api.secret": "$CLOUD_SECRET",
  $GCP_CONNECTOR_AUTH_CONFIG,
  "catalog.pattern": "$GCP_PROJECT",
  "schema.pattern": "$DATASET",
  "bigquery.query.location": "$GCP_BIGQUERY_LOCATION",
  "table.include.list": "$GCP_PROJECT.$DATASET.customers",
  "mode": "timestamp+incrementing",
  "timestamp.columns.mapping": ".*customers:[updated_at]",
  "incrementing.column.mapping": ".*customers:id",
  "topic.prefix": "bigquery_",
  "output.data.format": "AVRO",
  "output.key.format": "STRING",
  "tasks.max": "1"
}
EOF
wait_for_ccloud_connector_up $connector_name 180

log "Insert 1 more row"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest bq --project_id "$GCP_PROJECT" query --nouse_legacy_sql "INSERT INTO $DATASET.customers(id,first_name,last_name,email,updated_at) VALUES (3,'Edward','Walker','ed@walker.com',CURRENT_TIMESTAMP());"

sleep 10

log "Verifying topic bigquery_customers"
playground topic consume --topic bigquery_customers --min-expected-messages 3 --timeout 60

log "Do you want to delete the fully managed connector $connector_name ?"
check_if_continue

playground connector delete --connector $connector_name

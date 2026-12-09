#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "1.9.99"
then
     logwarn "minimal supported connector version is 2.0.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

GCP_BIGTABLE_REGION=${GCP_BIGTABLE_REGION:-${1:-europe-west2-a}}
# unique per environment, see cloud_resource_environment_id
GCP_BIGTABLE_INSTANCE="pg${USER}bg${GITHUB_RUN_NUMBER}${TAG_BASE}$(cloud_resource_environment_id)"
GCP_BIGTABLE_INSTANCE=${GCP_BIGTABLE_INSTANCE//[-.]/}

# the connector loads a service_account JSON key only: ADC is refused (see the GCP page of the docs)
GCP_CONNECTOR_NEEDS_SERVICE_ACCOUNT_KEY=true
handle_gcp_credentials

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     logwarn "this test is not supported with cfk"
     exit 111
fi
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.proxy.yml"

log "Doing gsutil authentication"
gcp_gcloud_config_container

set +e
log "Deleting instance, if required"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud bigtable instances delete $GCP_BIGTABLE_INSTANCE --project $GCP_PROJECT  << EOF
Y
EOF
set -e
log "Create a BigTable Instance and Database"
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud bigtable instances create $GCP_BIGTABLE_INSTANCE --project $GCP_PROJECT --cluster-config=id=$GCP_BIGTABLE_INSTANCE,zone=$GCP_BIGTABLE_REGION --display-name="playground-bigtable-instance"

function cleanup_cloud_resources {
  log "Delete GCP BigTable table kafka_big_query_stats"
  check_if_continue_before_cleanup
  docker run -i --volumes-from gcloud-config google/cloud-sdk:latest cbt -project $GCP_PROJECT -instance $GCP_BIGTABLE_INSTANCE deletetable kafka_big_query_stats

  log "Delete GCP BigTable instance $GCP_BIGTABLE_INSTANCE"
  check_if_continue_before_cleanup
docker run -i --volumes-from gcloud-config google/cloud-sdk:latest gcloud bigtable instances delete $GCP_BIGTABLE_INSTANCE --project $GCP_PROJECT  << EOF
Y
EOF

  docker rm -f gcloud-config
}
trap cleanup_cloud_resources EXIT

log "Sending messages to topic big_query_stats"
playground topic produce -t big_query_stats --nb-messages 1 --forced-value '{"users": {"name":"Bob","friends": "1000"}}' --key "simple-key-1" << 'EOF'
{
  "type": "record",
  "name": "myrecord",
  "fields": [
    {
      "name": "users",
      "type": {
        "name": "columnfamily",
        "type": "record",
        "fields": [
          {
            "name": "name",
            "type": "string"
          },
          {
            "name": "friends",
            "type": "string"
          }
        ]
      }
    }
  ]
}
EOF
playground topic produce -t big_query_stats --nb-messages 1 --forced-value '{"users": {"name":"Jess","friends": "10000"}}' --key "simple-key-2" << 'EOF'
{"type":"record","name":"myrecord","fields":[{"name":"users","type":{"name":"columnfamily","type":"record","fields":[{"name":"name","type":"string"},{"name":"friends","type":"string"}]}}]}
EOF
playground topic produce -t big_query_stats --nb-messages 1 --forced-value '{"users": {"name":"John","friends": "10000"}}' --key "simple-key-3" << 'EOF'
{"type":"record","name":"myrecord","fields":[{"name":"users","type":{"name":"columnfamily","type":"record","fields":[{"name":"name","type":"string"},{"name":"friends","type":"string"}]}}]}
EOF


IP=$(dig +short bigtableadmin.googleapis.com)
log "Blocking bigtableadmin.googleapis.com IP $IP to make sure proxy is used"
playground debug block-traffic --container connect --destination $IP --action start

log "Creating GCP BigTbale Sink connector"
playground connector create-or-update --connector gcp-bigtable-sink  << EOF
{
    "connector.class": "io.confluent.connect.gcp.bigtable.BigtableSinkConnector",
    "tasks.max" : "1",
    "topics" : "big_query_stats",
    "auto.create" : "true",
    "gcp.bigtable.credentials.path": "/tmp/keyfile.json",
    "gcp.bigtable.instance.id": "$GCP_BIGTABLE_INSTANCE",
    "gcp.bigtable.project.id": "$GCP_PROJECT",
    "proxy.url": "https://nginx-proxy:8888",
    "auto.create.tables": "true",
    "auto.create.column.families": "true",
    "table.name.format" : "kafka_\${topic}",
    "confluent.license": "",
    "confluent.topic.bootstrap.servers": "broker:9092",
    "confluent.topic.replication.factor": "1"
}
EOF

sleep 5

playground connector show-lag --connector gcp-bigtable-sink --max-wait 360

if [ -z "$GITHUB_RUN_NUMBER" ]
then
  # not running with github actions
  log "Doing gsutil authentication"
  gcp_gcloud_config_container

  log "Verify data is in GCP BigTable"
  docker run -i --volumes-from gcloud-config google/cloud-sdk:latest cbt -project $GCP_PROJECT -instance $GCP_BIGTABLE_INSTANCE read kafka_big_query_stats > /tmp/result.log  2>&1
  cat /tmp/result.log
  grep "Bob" /tmp/result.log
fi
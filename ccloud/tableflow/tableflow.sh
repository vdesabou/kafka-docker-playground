#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

bootstrap_ccloud_environment

if [ "$CLUSTER_CLOUD" != "aws" ] && [ "$CLUSTER_CLOUD" != "gcp" ]
then
    # the Iceberg REST Catalog endpoint of the docs exists for AWS and Google Cloud
    logwarn "⏭️ this example reads the table through the Iceberg REST Catalog of AWS or Google Cloud, the cluster is on $CLUSTER_CLOUD"
    exit 111
fi

ENVIRONMENT=${ENVIRONMENT:-$(playground state get ccloud.ENVIRONMENT)}
CLUSTER_ID=$(confluent kafka cluster describe -o json | jq -r '.id')
ORG_ID=$(confluent organization describe -o json | jq -r '.id')
TOPIC=tableflow_orders

# compute pool for the snapshot query of the last step: an existing one, or kdp-flink-<cloud>-<region>
bootstrap_ccloud_flink_compute_pool

TABLEFLOW_API_KEY=""
function cleanup_cloud_resources {
    set +e
    log "Disabling Tableflow on topic $TOPIC (the table in Confluent Managed Storage is deleted asynchronously)"
    confluent tableflow topic disable "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --force
    if [ -n "$TABLEFLOW_API_KEY" ]
    then
        log "Deleting the Tableflow API key $TABLEFLOW_API_KEY"
        confluent api-key delete "$TABLEFLOW_API_KEY" --force
    fi
    log "Deleting the Flink statements created by playground flink sql"
    playground flink cancel --environment ccloud --all --delete
    if [ -n "$GITHUB_RUN_NUMBER" ]
    then
        # the secrets store of the CI runner does not survive the job: the key would be lost
        delete_ccloud_flink_api_key
    fi
    playground topic delete --topic "$TOPIC"
    set -e
}
trap cleanup_cloud_resources EXIT

set +e
confluent tableflow topic disable "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --force > /dev/null 2>&1
playground topic delete --topic "$TOPIC"
sleep 3
set -e
playground topic create --topic "$TOPIC" --nb-partitions 1

log "Sending 10 orders to topic $TOPIC, Avro key and value: Tableflow needs a schema for both"
playground topic produce -t "$TOPIC" --nb-messages 10 --key-format avro --value-format avro --key '
{
  "type": "record",
  "name": "order_key",
  "fields": [
    {
      "name": "id",
      "type": {
        "type": "int",
        "arg.properties": {
          "iteration": { "start": 1 }
        }
      }
    }
  ]
}
' << 'EOF'
{
  "type": "record",
  "name": "order",
  "fields": [
    {
      "name": "id",
      "type": {
        "type": "int",
        "arg.properties": {
          "iteration": { "start": 1 }
        }
      }
    },
    {
      "name": "product",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["laptop", "phone", "tablet"]
        }
      }
    },
    {
      "name": "quantity",
      "type": {
        "type": "int",
        "arg.properties": {
          "range": { "min": 1, "max": 10 }
        }
      }
    }
  ]
}
EOF

log "Enabling Tableflow on topic $TOPIC: Iceberg table, Confluent Managed Storage, snapshots kept 1 day"
confluent tableflow topic enable "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --storage-type MANAGED --table-formats ICEBERG --retention-ms 86400000

log "Waiting for the Tableflow topic to be RUNNING"
phase=""
for i in $(seq 1 60)
do
    # right after enable, describe can answer "not found" for a few seconds
    described=$(confluent tableflow topic describe "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" -o json 2> /dev/null) || described="{}"
    phase=$(echo "$described" | jq -r '.phase // empty')
    if [ "$phase" == "RUNNING" ]
    then
        break
    fi
    if [ "$phase" == "FAILED" ] || [ "$(echo "$described" | jq -r '.suspended')" == "true" ]
    then
        logerror "❌ Tableflow topic $TOPIC is $phase (suspended: $(echo "$described" | jq -r '.suspended')): $(echo "$described" | jq -r '.error_message // empty')"
        exit 1
    fi
    sleep 10
done
echo "$described" | jq '{topic_name, phase, storage_type, table_formats, table_path, suspended}'
if [ "$phase" != "RUNNING" ]
then
    logerror "❌ Tableflow topic $TOPIC is not RUNNING after 10 minutes (phase: $phase)"
    exit 1
fi
log "✅ Tableflow topic $TOPIC is RUNNING"

log "Creating a Tableflow API key, to read the table through the Iceberg REST Catalog"
created=$(confluent api-key create --resource tableflow --description "kafka-docker-playground ccloud/tableflow (${USER})" -o json)
TABLEFLOW_API_KEY=$(echo "$created" | jq -r '.api_key')
TABLEFLOW_API_SECRET=$(echo "$created" | jq -r '.api_secret')

CATALOG_URI="https://tableflow.${CLUSTER_REGION}.${CLUSTER_CLOUD}.confluent.cloud/iceberg/catalog/organizations/${ORG_ID}/environments/${ENVIRONMENT}"
log "Iceberg REST Catalog: $CATALOG_URI (namespace: the cluster id $CLUSTER_ID, table: the topic name)"

# OAuth 2.0 client credentials of the Iceberg REST spec (what Spark, Trino or DuckDB do with key:secret)
function get_catalog_token {
    curl -s -X POST "$CATALOG_URI/v1/oauth/tokens" \
        --data-urlencode "grant_type=client_credentials" \
        --data-urlencode "client_id=$TABLEFLOW_API_KEY" \
        --data-urlencode "client_secret=$TABLEFLOW_API_SECRET" \
        --data-urlencode "scope=catalog" | jq -r '.access_token // empty'
}

token=""
for i in $(seq 1 12)
do
    # a new API key takes a moment to be usable
    token=$(get_catalog_token)
    if [ -n "$token" ]
    then
        break
    fi
    sleep 10
done
if [ -z "$token" ]
then
    logerror "❌ could not get a token from $CATALOG_URI/v1/oauth/tokens with the Tableflow API key"
    exit 1
fi

prefix=$(curl -s -H "Authorization: Bearer $token" "$CATALOG_URI/v1/config" | jq -r '.overrides.prefix // empty')
TABLE_URL="$CATALOG_URI/v1/${prefix:+$prefix/}namespaces/${CLUSTER_ID}/tables/${TOPIC}"

log "Waiting for a snapshot of the Iceberg table with the 10 records (a few minutes: on a low-throughput topic, Tableflow publishes about every 5 minutes, best-effort)"
total_records=0
for i in $(seq 1 60)
do
    if [ $((i % 20)) -eq 0 ]
    then
        # the token is short-lived
        token=$(get_catalog_token)
    fi
    table=$(curl -s -H "Authorization: Bearer $token" "$TABLE_URL")
    total_records=$(echo "$table" | jq -r '.metadata as $m | ($m.snapshots // [])[] | select(."snapshot-id" == $m."current-snapshot-id") | .summary."total-records" // "0"' 2>/dev/null)
    [[ "$total_records" =~ ^[0-9]+$ ]] || total_records=0
    if [ "$total_records" -ge 10 ]
    then
        break
    fi
    sleep 30
done
echo "$table" | jq '{location: .metadata.location, "format-version": .metadata."format-version", columns: [.metadata.schemas[-1].fields[].name], "current-snapshot-id": .metadata."current-snapshot-id", "total-records": $tr}' --arg tr "$total_records" 2>/dev/null || echo "$table" | head -c 2000
if [ "$total_records" -lt 10 ]
then
    logerror "❌ the current snapshot of table ${CLUSTER_ID}.${TOPIC} has $total_records records after 30 minutes, expected 10"
    exit 1
fi
log "✅ the Iceberg table ${CLUSTER_ID}.${TOPIC} has a snapshot with $total_records records"

log "Snapshot query with Flink: reads what Tableflow materialized, unioned with the newer records of the topic"
set +e
output=$(playground flink sql --environment ccloud << EOF
SET 'sql.snapshot.mode' = 'now';
SELECT COUNT(*) AS nb_orders FROM \`$TOPIC\`;
EOF
)
ret=$?
set -e
echo "$output"
if [ $ret -ne 0 ] || ! echo "$output" | grep -q -E "^\| +10 \|"
then
    logerror "❌ the snapshot query did not count 10 orders"
    exit 1
fi
log "✅ the snapshot query counts 10 orders"

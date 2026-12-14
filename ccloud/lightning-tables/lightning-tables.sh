#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# a Standard cluster when the example creates one (CLUSTER_NAME not set). playground run exports CLUSTER_TYPE=basic
# when --cluster-type is not passed, so basic can't be told apart from the default: it is replaced by standard
if [ -z "$CLUSTER_NAME" ] && { [ -z "$CLUSTER_TYPE" ] || [ "$CLUSTER_TYPE" == "basic" ]; }
then
    logwarn "🔋 this example creates a Standard cluster, not a Basic one (CLUSTER_TYPE was ${CLUSTER_TYPE:-not set})"
    export CLUSTER_TYPE=standard
fi
bootstrap_ccloud_environment

if [ "$CLUSTER_CLOUD" != "aws" ]
then
    logwarn "⏭️ Lightning Tables are only available on AWS, the cluster is on $CLUSTER_CLOUD"
    exit 111
fi

# confluent rtce and confluent lightning: Confluent CLI 4.82.0 or later
check_confluent_version 4.82.0
# a failure of the command itself (not logged in, API error) is a failure, not a skip
if ! rtce_regions=$(confluent rtce region list --cloud aws -o json)
then
    logerror "❌ confluent rtce region list --cloud aws failed"
    exit 1
fi
if ! echo "$rtce_regions" | jq -e --arg r "$CLUSTER_REGION" '[.. | strings | select(. == $r)] | length > 0' > /dev/null
then
    logwarn "⏭️ Lightning Tables are not available in region $CLUSTER_REGION (see confluent rtce region list --cloud aws)"
    exit 111
fi

ENVIRONMENT=${ENVIRONMENT:-$(playground state get ccloud.ENVIRONMENT)}
CLUSTER_ID=$(confluent kafka cluster describe -o json | jq -r '.id')
TOPIC=lt_orders
# responses of the HTTP query API: a folder per run, several sessions can run the example on the same machine
TMP_DIR=$(mktemp -d -t lightning-tables-XXXXXX)

GLOBAL_API_KEY=""
# set LIGHTNING_KEEP_RESOURCES=1 to keep what the example created (Lightning Table, topic, Global API key) for manual
# inspection and queries: they are billed until you delete them
function keep_resources_summary {
    logwarn "🧰 LIGHTNING_KEEP_RESOURCES is set: nothing is deleted, the Lightning Table is billed until you delete it"
    log "Lightning Table and topic $TOPIC (environment $ENVIRONMENT, cluster $CLUSTER_ID), query it with:"
    log "  confluent lightning query --sql \"SELECT * FROM $TOPIC LIMIT 10\" --environment $ENVIRONMENT --cluster $CLUSTER_ID"
    if [ -n "$GLOBAL_API_KEY" ]
    then
        # the secret can't be retrieved later: kept in a file readable by the user only, never in the logs
        KEEP_FILE="${TMPDIR:-/tmp}/kdp-lightning-tables-$GLOBAL_API_KEY.env"
        (umask 077; cat > "$KEEP_FILE" << KEEPEOF
GLOBAL_API_KEY=$GLOBAL_API_KEY
GLOBAL_API_SECRET=$GLOBAL_API_SECRET
TOKEN=$(printf '%s:%s' "$GLOBAL_API_KEY" "$GLOBAL_API_SECRET" | base64 | tr -d '\n')
QUERY_URL=https://sql.${CLUSTER_REGION}.aws.confluent.cloud/query/v1
KEEPEOF
)
        log "Global API key $GLOBAL_API_KEY: key, secret and Basic token in $KEEP_FILE (mode 600)"
        log "  source $KEEP_FILE; curl -s -X POST \$QUERY_URL -H \"Authorization: Basic \$TOKEN\" -H \"Content-Type: application/json\" -d '{\"catalog_name\": \"$ENVIRONMENT\", \"database_name\": \"$CLUSTER_ID\", \"query\": \"SELECT * FROM $TOPIC LIMIT 10\"}' | jq ."
    fi
    log "To delete them:"
    log "  confluent rtce rtce-topic delete $TOPIC --environment $ENVIRONMENT --cluster $CLUSTER_ID --force"
    log "  playground topic delete --topic $TOPIC"
    if [ -n "$GLOBAL_API_KEY" ]
    then
        log "  confluent api-key delete $GLOBAL_API_KEY --force; rm -f $KEEP_FILE"
    fi
}

function cleanup_cloud_resources {
    rm -rf "$TMP_DIR"
    if [ -n "$LIGHTNING_KEEP_RESOURCES" ]
    then
        keep_resources_summary
        return
    fi
    set +e
    log "Disabling the Lightning Table of topic $TOPIC"
    confluent rtce rtce-topic delete "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --force
    if [ -n "$GLOBAL_API_KEY" ]
    then
        log "Deleting the Global API key $GLOBAL_API_KEY"
        confluent api-key delete "$GLOBAL_API_KEY" --force
    fi
    playground topic delete --topic "$TOPIC"
    set -e
}
trap cleanup_cloud_resources EXIT

# a Lightning Table query, rows as a JSON array of objects (unquoted column names are in uppercase)
function lightning_query {
    confluent lightning query --sql "$1" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" -o json
}

# waits until a query returns the expected number of rows (the table is updated within 100 ms of new data, but the
# first load of an existing topic takes longer)
function wait_for_rows {
    local sql="$1"
    local expected="$2"
    local nb_rows=0
    for i in $(seq 1 30)
    do
        nb_rows=$(lightning_query "$sql" 2> /dev/null | jq 'length' 2> /dev/null) || nb_rows=0
        [[ "$nb_rows" =~ ^[0-9]+$ ]] || nb_rows=0
        if [ "$nb_rows" -eq "$expected" ]
        then
            return 0
        fi
        sleep 10
    done
    logerror "❌ \"$sql\" returns $nb_rows rows after 5 minutes, expected $expected"
    lightning_query "$sql"
    exit 1
}

set +e
confluent rtce rtce-topic delete "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --force > /dev/null 2>&1
playground topic delete --topic "$TOPIC"
sleep 3
set -e
playground topic create --topic "$TOPIC" --nb-partitions 1

log "Sending 10 orders to topic $TOPIC, Avro value: a Lightning Table needs a schema (Avro, Protobuf or JSON Schema)"
playground topic produce -t "$TOPIC" --nb-messages 10 --derive-value-schema-as AVRO << 'EOF'
{
  "type": "record",
  "name": "order",
  "fields": [
    {
      "name": "ORDER_ID",
      "type": {
        "type": "int",
        "arg.properties": {
          "iteration": { "start": 1 }
        }
      }
    },
    {
      "name": "PRODUCT",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["laptop", "phone", "tablet"]
        }
      }
    },
    {
      "name": "QUANTITY",
      "type": {
        "type": "int",
        "arg.properties": {
          "range": { "min": 1, "max": 10 }
        }
      }
    },
    {
      "name": "STATUS",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["pending", "shipped", "delivered"]
        }
      }
    }
  ]
}
EOF

log "Enabling the Lightning Table of topic $TOPIC (cleanup.policy=delete: append mode, every record is a row)"
confluent rtce rtce-topic create --cloud aws --region "$CLUSTER_REGION" --topic-name "$TOPIC" \
    --description "Customer orders: one row per order event, with ORDER_ID, PRODUCT, QUANTITY and STATUS" \
    --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --wait --timeout 30m
confluent rtce rtce-topic describe "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT"

log "Waiting for the Lightning Table to be ACTIVE in SHOW TABLES: it can be queried only then"
active=0
for i in $(seq 1 60)
do
    active=$(lightning_query "SHOW TABLES" 2> /dev/null | jq --arg t "$TOPIC" '[.[] | select(tostring | contains($t)) | select(tostring | contains("ACTIVE"))] | length' 2> /dev/null) || active=0
    [[ "$active" =~ ^[0-9]+$ ]] || active=0
    if [ "$active" -ge 1 ]
    then
        break
    fi
    sleep 10
done
lightning_query "SHOW TABLES" | jq .
if [ "$active" -lt 1 ]
then
    logerror "❌ the Lightning Table of topic $TOPIC is not ACTIVE after 10 minutes"
    exit 1
fi
log "✅ the Lightning Table of topic $TOPIC is ACTIVE"

log "Columns of the Lightning Table"
lightning_query "DESCRIBE $TOPIC" | jq .

log "Waiting for the 10 orders in the Lightning Table"
wait_for_rows "SELECT ORDER_ID FROM $TOPIC" 10
log "✅ the Lightning Table has the 10 orders"

# wait_for_rows retries: right after the table is ready, a query can fail once with "Query exceeded maximum execution
# time or the backend is unavailable"
log "Point lookup: ORDER_ID = 3"
wait_for_rows "SELECT ORDER_ID, PRODUCT, QUANTITY, STATUS FROM $TOPIC WHERE ORDER_ID = 3" 1
lightning_query "SELECT ORDER_ID, PRODUCT, QUANTITY, STATUS FROM $TOPIC WHERE ORDER_ID = 3" | jq . || true
log "✅ the point lookup returns 1 row"

log "Range scan: ORDER_ID between 4 and 8, sorted"
wait_for_rows "SELECT ORDER_ID, PRODUCT, STATUS FROM $TOPIC WHERE ORDER_ID >= 4 AND ORDER_ID <= 8 ORDER BY ORDER_ID" 5
lightning_query "SELECT ORDER_ID, PRODUCT, STATUS FROM $TOPIC WHERE ORDER_ID >= 4 AND ORDER_ID <= 8 ORDER BY ORDER_ID" | jq . || true
log "✅ the range scan returns 5 rows"

log "Sending 5 more orders: ORDER_ID 1 to 5 again. In append mode they are new rows, not updates"
playground topic produce -t "$TOPIC" --nb-messages 5 --derive-value-schema-as AVRO << 'EOF'
{
  "type": "record",
  "name": "order",
  "fields": [
    {
      "name": "ORDER_ID",
      "type": {
        "type": "int",
        "arg.properties": {
          "iteration": { "start": 1 }
        }
      }
    },
    {
      "name": "PRODUCT",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["laptop", "phone", "tablet"]
        }
      }
    },
    {
      "name": "QUANTITY",
      "type": {
        "type": "int",
        "arg.properties": {
          "range": { "min": 1, "max": 10 }
        }
      }
    },
    {
      "name": "STATUS",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["pending", "shipped", "delivered"]
        }
      }
    }
  ]
}
EOF
start=$SECONDS
wait_for_rows "SELECT ORDER_ID FROM $TOPIC" 15
log "✅ the Lightning Table has 15 rows, $((SECONDS - start)) seconds after the produce ended (polling every 10 seconds)"
wait_for_rows "SELECT ORDER_ID FROM $TOPIC WHERE ORDER_ID = 3" 2
log "✅ ORDER_ID = 3 now returns 2 rows: append mode keeps every record"

log "Creating a Global API key, for the HTTP query API (and the MCP endpoint of the Real-Time Context Engine)"
# the key expires the next day (a UTC date: valid through 23:59:59 UTC of that day, 1 day ahead is the minimum), in case
# the cleanup does not run. --expiration needs a Confluent CLI with confluentinc/cli#3500 (not in 4.83), and an
# organization with API key expiration enabled (Early Access): otherwise the server ignores the date
expiration_args=()
if confluent api-key create --help 2>&1 | grep -q -- "--expiration"
then
    expiration_args=(--expiration "$(date -u -d '+1 day' +%F 2> /dev/null || date -u -v+1d +%F)")
else
    logwarn "⏳ this Confluent CLI has no api-key create --expiration: the Global API key does not expire, the cleanup deletes it"
fi
created=$(confluent api-key create --resource global "${expiration_args[@]}" --description "kafka-docker-playground ccloud/lightning-tables (${USER})" -o json)
GLOBAL_API_KEY=$(echo "$created" | jq -r '.api_key')
GLOBAL_API_SECRET=$(echo "$created" | jq -r '.api_secret')
if [ ${#expiration_args[@]} -gt 0 ]
then
    expiration=$(confluent api-key describe "$GLOBAL_API_KEY" -o json 2> /dev/null | jq -r '[.. | .expiration? // empty] | first // empty')
    if [ -n "$expiration" ]
    then
        log "⏳ the Global API key $GLOBAL_API_KEY expires at the end of $expiration (UTC)"
    else
        logwarn "⏳ the Global API key $GLOBAL_API_KEY has no expiration: API key expiration is not enabled for this organization"
    fi
fi
TOKEN=$(printf '%s:%s' "$GLOBAL_API_KEY" "$GLOBAL_API_SECRET" | base64 | tr -d '\n')

QUERY_URL="https://sql.${CLUSTER_REGION}.aws.confluent.cloud/query/v1"
log "Point lookup with the HTTP query API: POST $QUERY_URL (catalog_name = environment, database_name = cluster)"
body=$(jq -n --arg env "$ENVIRONMENT" --arg lkc "$CLUSTER_ID" --arg q "SELECT ORDER_ID, PRODUCT, STATUS FROM $TOPIC WHERE ORDER_ID = 7" \
    '{catalog_name: $env, database_name: $lkc, query: $q, options: {max_result_rows: 10}}')
http_code=""
for i in $(seq 1 12)
do
    # a new API key takes a moment to be usable
    http_code=$(curl -s -o "$TMP_DIR/query-response.json" -w "%{http_code}" -X POST "$QUERY_URL" \
        -H "Content-Type: application/json" \
        -H "Authorization: Basic $TOKEN" \
        -d "$body")
    if [ "$http_code" == "200" ]
    then
        break
    fi
    sleep 10
done
jq . "$TMP_DIR/query-response.json" 2> /dev/null || cat "$TMP_DIR/query-response.json"
if [ "$http_code" != "200" ]
then
    logerror "❌ the HTTP query API returned $http_code, expected 200 (202 means the result is fetched asynchronously)"
    exit 1
fi
if [ "$(jq '.result.data | length' "$TMP_DIR/query-response.json")" -ne 1 ]
then
    logerror "❌ the HTTP query API did not return 1 row for ORDER_ID = 7"
    exit 1
fi
log "✅ the HTTP query API returns 1 row for ORDER_ID = 7"

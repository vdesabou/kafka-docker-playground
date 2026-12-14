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
    logwarn "⏭️ the Real-Time Context Engine is only available on AWS, the cluster is on $CLUSTER_CLOUD"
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
    logwarn "⏭️ the Real-Time Context Engine is not available in region $CLUSTER_REGION (see confluent rtce region list --cloud aws)"
    exit 111
fi

ENVIRONMENT=${ENVIRONMENT:-$(playground state get ccloud.ENVIRONMENT)}
CLUSTER_ID=$(confluent kafka cluster describe -o json | jq -r '.id')
ORG_ID=$(confluent organization describe -o json | jq -r '.id')
TOPIC=rtce_orders
# headers and bodies of the MCP calls: a folder per run, several sessions can run the example on the same machine
TMP_DIR=$(mktemp -d -t rtce-mcp-XXXXXX)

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
        KEEP_FILE="${TMPDIR:-/tmp}/kdp-rtce-mcp-$GLOBAL_API_KEY.env"
        (umask 077; cat > "$KEEP_FILE" << KEEPEOF
GLOBAL_API_KEY=$GLOBAL_API_KEY
GLOBAL_API_SECRET=$GLOBAL_API_SECRET
TOKEN=$(printf '%s:%s' "$GLOBAL_API_KEY" "$GLOBAL_API_SECRET" | base64 | tr -d '\n')
MCP_URL=$MCP_URL
KEEPEOF
)
        log "Global API key $GLOBAL_API_KEY: key, secret and Basic token in $KEEP_FILE (mode 600)"
        log "  source $KEEP_FILE; claude mcp add --transport http confluent-rtce \"\$MCP_URL\" --header \"Authorization: Basic \$TOKEN\""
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

set +e
confluent rtce rtce-topic delete "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --force > /dev/null 2>&1
playground topic delete --topic "$TOPIC"
sleep 3
set -e
playground topic create --topic "$TOPIC" --nb-partitions 1

log "Sending 10 orders to topic $TOPIC, Avro value"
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

log "Enabling the Lightning Table of topic $TOPIC: the description is what an agent reads in listTopics"
confluent rtce rtce-topic create --cloud aws --region "$CLUSTER_REGION" --topic-name "$TOPIC" \
    --description "Customer orders: one row per order event, with ORDER_ID, PRODUCT, QUANTITY and STATUS (pending, shipped or delivered)" \
    --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --wait --timeout 30m
confluent rtce rtce-topic describe "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT"

log "Creating a Global API key: the MCP endpoint uses HTTP Basic authentication with it"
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
created=$(confluent api-key create --resource global "${expiration_args[@]}" --description "kafka-docker-playground ccloud/rtce (${USER})" -o json)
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

MCP_URL="https://mcp.${CLUSTER_REGION}.aws.confluent.cloud/mcp/v1/context-engine/organizations/${ORG_ID}/environments/${ENVIRONMENT}/kafka-clusters/${CLUSTER_ID}"
log "MCP endpoint of the Real-Time Context Engine: $MCP_URL"

MCP_SESSION_ID=""
MCP_HTTP_CODE=""
# sends one JSON-RPC message to the MCP endpoint (streamable HTTP transport) and sets MCP_HTTP_CODE. Call it directly,
# not in $(...): a command substitution is a subshell, MCP_HTTP_CODE would not be set in the caller
function mcp_post {
    local session_header=()
    if [ -n "$MCP_SESSION_ID" ]
    then
        session_header=(-H "Mcp-Session-Id: $MCP_SESSION_ID")
    fi
    MCP_HTTP_CODE=$(curl -s -D "$TMP_DIR/headers.txt" -o "$TMP_DIR/body.txt" -w "%{http_code}" -X POST "$MCP_URL" \
        -H "Content-Type: application/json" \
        -H "Accept: application/json, text/event-stream" \
        -H "Authorization: Basic $TOKEN" \
        "${session_header[@]}" \
        -d "$1") || MCP_HTTP_CODE="000"
}

# prints the JSON-RPC response of the last mcp_post: the server answers with application/json or with a
# text/event-stream, whose data: line is the response
function mcp_response {
    if grep -qi "^content-type: text/event-stream" "$TMP_DIR/headers.txt"
    then
        grep "^data:" "$TMP_DIR/body.txt" | tail -1 | sed 's/^data: *//'
    else
        cat "$TMP_DIR/body.txt"
    fi
}

# calls an MCP tool and prints the text content of its result: a JSON envelope {"status": "success", "rows": ...} or
# {"status": "error", "error": {"code", "message", "retryable", "guidance"}}. Fails on a JSON-RPC error, a tool error
# or an envelope with status error (the MCP call itself then succeeds)
function mcp_tool_call {
    local name="$1"
    local arguments="$2"
    local response
    local text
    mcp_post "$(jq -n -c --arg name "$name" --argjson args "$arguments" '{jsonrpc: "2.0", id: 3, method: "tools/call", params: {name: $name, arguments: $args}}')"
    response=$(mcp_response)
    if [ "$MCP_HTTP_CODE" != "200" ] || echo "$response" | jq -e '.error != null or .result.isError == true' > /dev/null 2>&1
    then
        # stderr: stdout is captured by the caller
        logerror "❌ tools/call $name returned HTTP $MCP_HTTP_CODE" >&2
        echo "$response" >&2
        return 1
    fi
    text=$(echo "$response" | jq -r '[.result.content[]? | select(.type == "text") | .text] | join("\n")')
    if echo "$text" | jq -e '.status? == "error"' > /dev/null 2>&1
    then
        logerror "❌ tools/call $name returned $(echo "$text" | jq -r '.error.code // "an error"'): $(echo "$text" | jq -r '.error.message // empty')" >&2
        echo "$text" >&2
        return 1
    fi
    echo "$text"
}

# number of rows in a queryData envelope: {"rows": {"schema": {"columns": [...]}, "data": [{"row": [...]}, ...]}}
# (each row an array of string values, in the order of the columns), or "rows" as a plain array
function query_data_row_count {
    jq 'if (.rows | type) == "object" then (.rows.data // [] | length) elif (.rows | type) == "array" then (.rows | length) else 0 end' 2> /dev/null
}

# values of a column in a queryData envelope, one per line
function query_data_column {
    jq -r --arg c "$1" '(.rows.schema.columns | map(.name) | index($c)) as $i | .rows.data[]? | .row[$i]' 2> /dev/null
}

log "MCP initialize"
initialize='{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"kafka-docker-playground","version":"1.0"}}}'
for i in $(seq 1 12)
do
    # a new API key takes a moment to be usable
    mcp_post "$initialize"
    if [ "$MCP_HTTP_CODE" == "200" ]
    then
        break
    fi
    sleep 10
done
if [ "$MCP_HTTP_CODE" != "200" ]
then
    logerror "❌ MCP initialize returned HTTP $MCP_HTTP_CODE"
    cat "$TMP_DIR/body.txt"
    exit 1
fi
response=$(mcp_response)
echo "$response" | jq '.result.serverInfo // .result'
MCP_SESSION_ID=$(grep -i "^mcp-session-id:" "$TMP_DIR/headers.txt" | head -1 | cut -d ':' -f 2- | tr -d ' \r')
mcp_post '{"jsonrpc":"2.0","method":"notifications/initialized"}'
log "✅ MCP session initialized${MCP_SESSION_ID:+ (Mcp-Session-Id $MCP_SESSION_ID)}"

log "MCP tools/list"
mcp_post '{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}'
if [ "$MCP_HTTP_CODE" != "200" ]
then
    logerror "❌ MCP tools/list returned HTTP $MCP_HTTP_CODE"
    cat "$TMP_DIR/body.txt"
    exit 1
fi
response=$(mcp_response)
echo "$response" | jq '[.result.tools[] | {name, description, required: .inputSchema.required}]'
for tool in listTopics getMetadata queryData
do
    if ! echo "$response" | jq -e --arg t "$tool" '[.result.tools[].name] | index($t) != null' > /dev/null
    then
        logerror "❌ tool $tool is not in tools/list"
        exit 1
    fi
done
log "✅ tools/list returns listTopics, getMetadata and queryData"

log "listTopics: waiting for topic $TOPIC (only topics with a Lightning Table, and that the principal can read, are listed)"
found=0
for i in $(seq 1 30)
do
    text=$(mcp_tool_call listTopics '{}' 2> /dev/null) || text=""
    if echo "$text" | grep -q "$TOPIC"
    then
        found=1
        break
    fi
    sleep 10
done
echo "$text" | jq . 2> /dev/null || echo "$text"
if [ $found -ne 1 ]
then
    logerror "❌ listTopics does not return $TOPIC after 5 minutes"
    exit 1
fi
log "✅ listTopics returns $TOPIC"

log "getMetadata: columns of $TOPIC (an agent calls it before queryData, to use the right column names)"
text=$(mcp_tool_call getMetadata "$(jq -n -c --arg t "$TOPIC" '{topic_name: $t}')")
echo "$text" | jq . 2> /dev/null || echo "$text"
for column in ORDER_ID PRODUCT QUANTITY STATUS
do
    if ! echo "$text" | grep -q "$column"
    then
        logerror "❌ getMetadata does not return column $column"
        exit 1
    fi
done
log "✅ getMetadata returns the 4 columns"

log "queryData: the 10 orders (max_result_rows is 200 at most)"
nb_rows=0
for i in $(seq 1 30)
do
    if text=$(mcp_tool_call queryData "$(jq -n -c --arg t "$TOPIC" --arg q "SELECT ORDER_ID, PRODUCT, STATUS FROM $TOPIC ORDER BY ORDER_ID LIMIT 200" '{topic_name: $t, query: $q, max_result_rows: 200}')" 2> "$TMP_DIR/error.txt")
    then
        nb_rows=$(echo "$text" | query_data_row_count) || nb_rows=0
        [[ "$nb_rows" =~ ^[0-9]+$ ]] || nb_rows=0
        if [ "$nb_rows" -eq 10 ]
        then
            break
        fi
        log "⏳ queryData returns $nb_rows rows, waiting for 10"
    else
        log "⏳ queryData failed: $(head -1 "$TMP_DIR/error.txt")"
        if grep -q '"retryable": *false' "$TMP_DIR/error.txt"
        then
            # a syntax or validation error won't go away by retrying
            break
        fi
    fi
    sleep 10
done
if [ "$nb_rows" -ne 10 ]
then
    logerror "❌ queryData returns $nb_rows rows, expected 10"
    cat "$TMP_DIR/error.txt" 2> /dev/null
    echo "$text" | jq . 2> /dev/null || echo "$text"
    exit 1
fi
echo "$text" | jq -c '{status, columns: [.rows.schema.columns[]?.name], first_rows: [.rows.data[:3][]?.row]}' 2> /dev/null || echo "$text"
log "✅ queryData returns the 10 orders"

log "queryData: point lookup ORDER_ID = 3"
text=$(mcp_tool_call queryData "$(jq -n -c --arg t "$TOPIC" --arg q "SELECT ORDER_ID, PRODUCT, QUANTITY, STATUS FROM $TOPIC WHERE ORDER_ID = 3" '{topic_name: $t, query: $q, max_result_rows: 10}')")
echo "$text" | jq . 2> /dev/null || echo "$text"
if [ "$(echo "$text" | query_data_row_count)" != "1" ] || [ "$(echo "$text" | query_data_column ORDER_ID)" != "3" ]
then
    logerror "❌ queryData did not return 1 row for ORDER_ID = 3"
    exit 1
fi
log "✅ queryData returns 1 row for ORDER_ID = 3"

log "🤖 To let Claude Code query this topic in natural language (\"which orders are still pending?\"), with your own Global API key:"
log "claude mcp add --transport http confluent-rtce \"$MCP_URL\" --header \"Authorization: Basic \$(printf '%s:%s' <global_api_key> <global_api_secret> | base64)\""

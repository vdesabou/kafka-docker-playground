#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

bootstrap_ccloud_environment

# tag and business metadata definitions are shared by the whole environment (the CI environment too): unique names,
# deleted at the end and on failure
SUFFIX="$(date +%s)${GITHUB_RUN_NUMBER}"
TOPIC="catalog_orders_${SUFFIX}"
TAG_PII="kdp_pii_${SUFFIX}"
TAG_GOLD="kdp_gold_${SUFFIX}"
BM_TEAM="kdp_team_${SUFFIX}"
# business metadata needs the Stream Governance Advanced package of the environment: set when its definition is created
BM_CREATED=""
# the tag definitions created so far: the cleanup deletes only those (a run failing before them would retry 404s)
TAGS_CREATED=()

function cleanup_cloud_resources {
    set +e
    log "🧹 Deleting the topic, the tag and the business metadata definitions created by this example"
    if [ -n "$BM_CREATED" ]
    then
        playground topic business-metadata remove --topic "$TOPIC" --name "$BM_TEAM" > /dev/null 2>&1
    fi
    playground topic tag remove --topic "$TOPIC" --tag "$TAG_PII" --field email > /dev/null 2>&1
    playground topic tag remove --topic "$TOPIC" --tag "$TAG_GOLD" > /dev/null 2>&1
    playground topic delete --topic "$TOPIC"
    # the catalog refuses to delete a definition still assigned to an entity (HTTP 409): retry while it catches up
    definitions=()
    for tag in "${TAGS_CREATED[@]}"
    do
        definitions+=("tag:$tag")
    done
    if [ -n "$BM_CREATED" ]
    then
        definitions+=("business-metadata:$BM_TEAM")
    fi
    for definition in "${definitions[@]}"
    do
        kind="${definition%%:*}"
        name="${definition#*:}"
        for i in $(seq 1 12)
        do
            if [ "$kind" == "tag" ]
            then
                playground topic tag delete --tag "$name" && break
            else
                playground topic business-metadata delete --name "$name" && break
            fi
            sleep 10
        done
    done
    set -e
}
trap cleanup_cloud_resources EXIT

# Runs a command until it succeeds and its output contains an expected string: the Stream Catalog is updated
# asynchronously (a new topic or schema, a new tag, new values can take a minute to show up)
function wait_for_catalog {
    expected="$1"
    shift
    for i in $(seq 1 18)
    do
        set +e
        output=$("$@" 2>&1)
        ret=$?
        set -e
        if [ $ret -eq 0 ] && echo "$output" | grep -q -- "$expected"
        then
            echo "$output"
            return 0
        fi
        log "⏳ not yet in the Stream Catalog ($i/18), retrying in 10 seconds"
        sleep 10
    done
    echo "$output"
    logerror "❌ '$expected' not found after 3 minutes: $*"
    exit 1
}

playground topic create --topic "$TOPIC" --nb-partitions 1

log "📤 Sending 5 Avro orders to topic $TOPIC: the schema (subject $TOPIC-value) is registered in Schema Registry"
playground topic produce -t "$TOPIC" --nb-messages 5 --value-format avro << 'EOF'
{
  "type": "record",
  "name": "order",
  "namespace": "com.example.catalog",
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
      "name": "email",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["alice@example.com", "bob@example.com"]
        }
      }
    },
    {
      "name": "amount",
      "type": {
        "type": "double",
        "arg.properties": {
          "range": { "min": 1, "max": 100 }
        }
      }
    }
  ]
}
EOF

log "🏷️ Tag definitions: $TAG_PII for topics and schema fields, $TAG_GOLD for topics"
playground topic tag create --tag "$TAG_PII" --description "Personally identifiable information" --entity-types kafka_topic,sr_field
TAGS_CREATED+=("$TAG_PII")
playground topic tag create --tag "$TAG_GOLD" --description "Gold data product"
TAGS_CREATED+=("$TAG_GOLD")
playground topic tag list | grep "$TAG_PII"
playground topic tag list | grep "$TAG_GOLD"

log "🏷️ Tagging topic $TOPIC with $TAG_GOLD (waiting for the topic to show up in the Stream Catalog)"
wait_for_catalog "added" playground topic tag add --topic "$TOPIC" --tag "$TAG_GOLD"

log "🏷️ Tagging field email of the value schema with $TAG_PII (waiting for the schema to show up in the Stream Catalog)"
wait_for_catalog "added" playground topic tag add --topic "$TOPIC" --tag "$TAG_PII" --field email

log "🔎 Tags of the topic and of the field"
wait_for_catalog "$TAG_GOLD" playground topic tag show --topic "$TOPIC"
wait_for_catalog "$TAG_PII" playground topic tag show --topic "$TOPIC" --field email

log "🔎 Search by tag: topics with $TAG_GOLD, schema fields with $TAG_PII"
wait_for_catalog ":$TOPIC" playground topic tag search --tag "$TAG_GOLD"
wait_for_catalog "email" playground topic tag search --tag "$TAG_PII" --fields
log "✅ topic $TOPIC found by tag $TAG_GOLD, field email found by tag $TAG_PII"

log "🧽 Removing the tag of the field and checking it is gone"
playground topic tag remove --topic "$TOPIC" --tag "$TAG_PII" --field email
wait_for_catalog "No tag" playground topic tag show --topic "$TOPIC" --field email
log "✅ field email has no tag anymore"

log "📇 Business metadata definition $BM_TEAM with attributes teamName and slackChannel"
set +e
bm_output=$(playground topic business-metadata create --name "$BM_TEAM" --attribute teamName --attribute slackChannel --description "Team owning the data" 2>&1)
bm_ret=$?
set -e
echo "$bm_output"
if [ $bm_ret -ne 0 ] && echo "$bm_output" | grep -q "Stream Governance Advanced"
then
    logwarn "🤷 business metadata skipped: it needs the Stream Governance Advanced package of the environment (Essentials here)"
    exit 0
elif [ $bm_ret -ne 0 ]
then
    logerror "❌ business metadata definition $BM_TEAM could not be created"
    exit 1
fi
BM_CREATED=1
playground topic business-metadata list | grep "$BM_TEAM"

log "✍️ Business metadata values on topic $TOPIC"
playground topic business-metadata set --topic "$TOPIC" --name "$BM_TEAM" --value teamName=payments --value slackChannel=payments-oncall
wait_for_catalog "payments-oncall" playground topic business-metadata show --topic "$TOPIC"

log "🔎 Search by attribute value: topics whose $BM_TEAM.teamName starts with pay"
wait_for_catalog ":$TOPIC" playground topic business-metadata search --name "$BM_TEAM" --attribute teamName --value pay

log "✍️ Updating teamName to payments-eu (the values exist already: PUT instead of POST)"
playground topic business-metadata set --topic "$TOPIC" --name "$BM_TEAM" --value teamName=payments-eu --value slackChannel=payments-oncall
wait_for_catalog ":$TOPIC" playground topic business-metadata search --name "$BM_TEAM" --attribute teamName --value payments-eu
log "✅ topic $TOPIC found by $BM_TEAM.teamName=payments-eu"


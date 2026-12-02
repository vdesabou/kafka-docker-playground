#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the consumer is invited by email: by default the user logged in to the confluent CLI (CONFLUENT_CLOUD_EMAIL, as in
# CI), never someone else
STREAM_SHARING_CONSUMER_EMAIL=${STREAM_SHARING_CONSUMER_EMAIL:-$CONFLUENT_CLOUD_EMAIL}
if [ -z "$STREAM_SHARING_CONSUMER_EMAIL" ]
then
    # not exported: 'playground run' only loads the variables it knows about, look in the playground secrets too
    STREAM_SHARING_CONSUMER_EMAIL=$(playground secrets get CONFLUENT_CLOUD_EMAIL --reveal 2> /dev/null) || STREAM_SHARING_CONSUMER_EMAIL=""
fi
if [ -z "$STREAM_SHARING_CONSUMER_EMAIL" ]
then
    logerror "❌ set STREAM_SHARING_CONSUMER_EMAIL (or CONFLUENT_CLOUD_EMAIL) to an email address you own: Confluent Cloud sends the invitation to it"
    exit 1
fi

bootstrap_ccloud_environment

cluster_id=$(confluent kafka cluster describe -o json | jq -r '.id')
if [ -z "$ENVIRONMENT" ]
then
    ENVIRONMENT=$(playground state get ccloud.ENVIRONMENT)
fi
log "🌐 environment $ENVIRONMENT, cluster $cluster_id"

# a topic per run: an email can be invited only once to a topic, a leftover share of a failed run would block the next one
topic="stream_sharing_orders_$(date +%s)"
subject="${topic}-value"
share_id=""

function cleanup_cloud_resources {
    set +e
    if [ -n "$share_id" ]
    then
        log "🧹 deleting provider share $share_id"
        confluent stream-share provider share delete "$share_id" --force > /dev/null 2>&1
    fi
    log "🧹 deleting topic $topic and subject $subject"
    playground topic delete --topic "$topic" > /dev/null 2>&1
    playground schema delete --subject "$subject" --permanent > /dev/null 2>&1
    set -e
}
trap cleanup_cloud_resources EXIT

playground topic create --topic "$topic" --nb-partitions 1

log "Sending 10 Avro orders to topic $topic (subject $subject in the Schema Registry of the environment)"
playground topic produce -t "$topic" --nb-messages 10 --value-format avro << 'EOF'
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
    }
  ]
}
EOF

log "✉️ Provider: sharing topic $topic and subject $subject with $STREAM_SHARING_CONSUMER_EMAIL (confluent stream-share provider invite create)"
set +e
invite_output=$(confluent stream-share provider invite create --email "$STREAM_SHARING_CONSUMER_EMAIL" --environment "$ENVIRONMENT" --cluster "$cluster_id" --topic "$topic" --schema-registry-subjects "$subject" -o json 2>&1)
ret=$?
set -e
echo "$invite_output"
if [ $ret -ne 0 ]
then
    logerror "❌ the invitation failed. Stream Sharing must be enabled for the organization (Administration > Organization settings > Stream Sharing) and the user must be OrganizationAdmin or EnvironmentAdmin"
    exit 1
fi
share_id=$(echo "$invite_output" | jq -r '.id // empty' 2>/dev/null)
if [ -z "$share_id" ]
then
    share_id=$(echo "$invite_output" | grep -oE 'ss-[a-zA-Z0-9]+' | head -1)
fi
if [ -z "$share_id" ]
then
    logerror "❌ no provider share id (ss-xxx) in the output of invite create"
    exit 1
fi
log "✅ provider share $share_id created"

log "🔎 Provider: describing share $share_id"
confluent stream-share provider share describe "$share_id" -o json | tee /tmp/stream-share-describe.json
status=$(jq -r '.status // empty' /tmp/stream-share-describe.json)
consumer=$(jq -r '.consumer_name // empty' /tmp/stream-share-describe.json)
if [ "$(echo "$status" | tr a-z A-Z)" != "INVITED" ]
then
    logerror "❌ share $share_id status is '$status', expected INVITED (not redeemed yet)"
    exit 1
fi
if [ "$consumer" != "$STREAM_SHARING_CONSUMER_EMAIL" ]
then
    logerror "❌ share $share_id consumer is '$consumer', expected $STREAM_SHARING_CONSUMER_EMAIL"
    exit 1
fi
log "✅ share $share_id is INVITED, consumer $consumer"

log "🔎 Provider: listing the shares of the organization"
confluent stream-share provider share list -o json | tee /tmp/stream-share-list.json
if ! jq -e --arg id "$share_id" 'map(select(.id == $id)) | length == 1' /tmp/stream-share-list.json > /dev/null
then
    logerror "❌ share $share_id is not in the provider shares"
    exit 1
fi
log "✅ share $share_id listed in the provider shares"

log "✉️ Provider: resending the invitation (confluent stream-share provider invite resend)"
confluent stream-share provider invite resend "$share_id"
log "✅ invitation of $share_id resent"

log "🔎 Consumer: the shares of the user logged in to the confluent CLI (unredeemed shares are visible from any organization)"
confluent stream-share consumer share list -o json | tee /tmp/stream-share-consumer-list.json || true
if jq -e --arg id "$share_id" 'map(select(.id == $id)) | length == 1' /tmp/stream-share-consumer-list.json > /dev/null 2>&1
then
    log "✅ share $share_id is visible to the consumer"
else
    logwarn "🤷 share $share_id is not in 'confluent stream-share consumer share list' (expected only when the invited email is the logged-in user)"
fi

logwarn "🎟️ redeeming (confluent stream-share consumer redeem <token>) needs the token of the invitation email: not scriptable, see the README to do it by hand"

log "🗑️ Provider: revoking the share (confluent stream-share provider share delete)"
confluent stream-share provider share delete "$share_id" --force
set +e
describe_after=$(confluent stream-share provider share describe "$share_id" -o json 2>&1)
ret=$?
set -e
status_after=$(echo "$describe_after" | jq -r '.status // empty' 2>/dev/null)
if [ $ret -eq 0 ] && [ -n "$status_after" ] && [ "$(echo "$status_after" | tr a-z A-Z)" != "DELETED" ] && [ "$(echo "$status_after" | tr a-z A-Z)" != "DEACTIVATED" ]
then
    echo "$describe_after"
    logerror "❌ share $share_id still exists after delete (status '$status_after')"
    exit 1
fi
log "✅ share $share_id revoked (status: ${status_after:-gone})"
share_id=""

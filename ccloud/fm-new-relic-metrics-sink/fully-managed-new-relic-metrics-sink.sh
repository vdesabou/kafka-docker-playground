#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

NEW_RELIC_LICENSE_KEY=${NEW_RELIC_LICENSE_KEY:-$1}
NEW_RELIC_USER_KEY=${NEW_RELIC_USER_KEY:-$2}
NEW_RELIC_ACCOUNT_ID=${NEW_RELIC_ACCOUNT_ID:-$3}
NEW_RELIC_REGION=${NEW_RELIC_REGION:-$4}

if [ -z "$NEW_RELIC_LICENSE_KEY" ]
then
     logerror "NEW_RELIC_LICENSE_KEY is not set. Export it as environment variable or pass it as argument"
     exit 1
fi

if [ -z "$NEW_RELIC_USER_KEY" ]
then
     logerror "NEW_RELIC_USER_KEY is not set. Export it as environment variable or pass it as argument"
     exit 1
fi

if [ -z "$NEW_RELIC_ACCOUNT_ID" ]
then
     logerror "NEW_RELIC_ACCOUNT_ID is not set. Export it as environment variable or pass it as argument"
     exit 1
fi

if [ -z "$NEW_RELIC_REGION" ]
then
     logerror "NEW_RELIC_REGION is not set. Export it as environment variable or pass it as argument"
     exit 1
fi

case "$NEW_RELIC_REGION" in
  US) NEW_RELIC_GRAPHQL_URL="https://api.newrelic.com/graphql" ;;
  EU) NEW_RELIC_GRAPHQL_URL="https://api.eu.newrelic.com/graphql" ;;
  *)
     logerror "NEW_RELIC_REGION must be US or EU (the data center region of the New Relic account), got $NEW_RELIC_REGION"
     exit 1
     ;;
esac

bootstrap_ccloud_environment

set +e
playground topic delete --topic new-relic-metrics-topic
sleep 3
playground topic create --topic new-relic-metrics-topic --nb-partitions 1
set -e

connector_name="NewRelicMetricsSink_$USER"
set +e
playground connector delete --connector $connector_name > /dev/null 2>&1
set -e

log "Creating fully managed connector"
playground connector create-or-update --connector $connector_name << EOF
{
  "connector.class": "NewRelicMetricsSink",
  "name": "$connector_name",
  "kafka.auth.mode": "KAFKA_API_KEY",
  "kafka.api.key": "$CLOUD_KEY",
  "kafka.api.secret": "$CLOUD_SECRET",
  "topics": "new-relic-metrics-topic",
  "input.data.format": "JSON",
  "newrelic.ingest.api.key": "$NEW_RELIC_LICENSE_KEY",
  "newrelic.datacenter.region": "$NEW_RELIC_REGION",
  "behavior.on.error": "fail",
  "tasks.max": "1"
}
EOF
wait_for_ccloud_connector_up $connector_name 180

# a unique attribute, to find the metrics of this run only
RUN_ID="playground-${USER}-${GITHUB_RUN_NUMBER}-$RANDOM"
# the Metric API drops data points older than 48 hours: use the current time, in milliseconds
TIMESTAMP=$(date +%s)000

# attributes must be a map: a JSON string in its place fails the conversion
log "Sending a gauge and a count metric to topic new-relic-metrics-topic"
playground topic produce -t new-relic-metrics-topic --nb-messages 2 << EOF
{"name": "kdp.playground.gauge", "type": "gauge", "value": 7.8, "timestamp": $TIMESTAMP, "attributes": {"host.name": "dev.server.com", "run.id": "$RUN_ID"}}
{"name": "kdp.playground.count", "type": "count", "value": 3, "timestamp": $TIMESTAMP, "interval.ms": 10000, "attributes": {"host.name": "dev.server.com", "run.id": "$RUN_ID"}}
EOF

connectorId=$(get_ccloud_connector_lcc $connector_name)

log "Verifying topic success-$connectorId"
playground topic consume --topic success-$connectorId --min-expected-messages 2 --timeout 60

playground topic consume --topic error-$connectorId --min-expected-messages 0

playground connector show-lag --max-wait 300

log "Waiting for the metrics of run.id $RUN_ID in New Relic (NRQL through NerdGraph)"
NRQL="FROM Metric SELECT latest(kdp.playground.gauge) AS gauge, sum(kdp.playground.count) AS total WHERE run.id = '$RUN_ID' SINCE 1 hour ago"
MAX_WAIT=300
CUR_WAIT=0
while true
do
     result=$(jq -n --arg query "{ actor { account(id: $NEW_RELIC_ACCOUNT_ID) { nrql(query: \"$NRQL\") { results } } } }" '{query: $query}' \
          | curl -s -X POST "$NEW_RELIC_GRAPHQL_URL" -H "Content-Type: application/json" -H "API-Key: $NEW_RELIC_USER_KEY" -d @-)
     gauge=$(echo "$result" | jq -r '.data.actor.account.nrql.results[0].gauge // empty' 2> /dev/null)
     count=$(echo "$result" | jq -r '.data.actor.account.nrql.results[0].total // empty' 2> /dev/null)
     if [ -n "$gauge" ] && [ "$gauge" != "null" ] && [ -n "$count" ] && [ "$count" != "null" ] && [ "$count" != "0" ]
     then
          log "✅ Found in New Relic: kdp.playground.gauge = $gauge, kdp.playground.count = $count"
          break
     fi
     if echo "$result" | jq -e '.errors' > /dev/null 2>&1
     then
          logerror "NerdGraph returned an error (check NEW_RELIC_USER_KEY, NEW_RELIC_ACCOUNT_ID and NEW_RELIC_REGION)"
          echo "$result" | jq '.errors'
          exit 1
     fi
     sleep 10
     CUR_WAIT=$(( CUR_WAIT+10 ))
     if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
     then
          logerror "The metrics of run.id $RUN_ID were not found in New Relic after $MAX_WAIT seconds"
          echo "$result" | jq . 2> /dev/null || echo "$result"
          exit 1
     fi
done

log "Do you want to delete the fully managed connector $connector_name ?"
check_if_continue

playground connector delete --connector $connector_name

#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# Control Center next-gen (Prometheus, Alertmanager): "the version included with Confluent Platform 8.0 and later"
if ! version_gt $TAG_BASE "7.99.99"
then
    logwarn "Control Center next-gen (Prometheus and Alertmanager) comes with CP 8.0 or later"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example needs the 3 brokers and Control Center of the plaintext environment"
    exit 111
fi

# the config folder shared by Control Center, Prometheus and Alertmanager: a fresh copy at each run (Control Center
# writes the triggers and actions of its UI in it)
rm -rf "${DIR}/c3-config"
cp -R "${DIR}/c3-config-template" "${DIR}/c3-config"

export ENABLE_KAFKA_NODES=true
export ENABLE_CONTROL_CENTER=true
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

ALERT="PlaygroundUnderReplicatedPartitions"

# GET on the API of Prometheus or Control Center, from the connect container (the JSON line only: playground
# container exec prints its log line on stdout too)
function api_get () {
    playground container exec -c connect --command "curl -s '$1'" 2>/dev/null | grep -E '^[[{]' || true
}

log "Step 1: Prometheus loaded the alerting rule of the example, and sends the alerts to Alertmanager"
MAX_WAIT=120
CUR_WAIT=0
until api_get "http://prometheus-c3-v2:9090/api/v1/rules" | jq -e --arg name "$ALERT" '[.data.groups[]?.rules[]? | select(.name == $name)] | length > 0' > /dev/null 2>&1
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [ $CUR_WAIT -ge $MAX_WAIT ]
    then
        logerror "❌ Prometheus did not load the rule $ALERT (is CONFIG_PATH=/mnt/config set on prometheus-c3-v2?)"
        api_get "http://prometheus-c3-v2:9090/api/v1/status/config" | jq -r '.data.yaml' 2>/dev/null | head -30
        exit 1
    fi
done
log "✅ rule $ALERT loaded by Prometheus"
alertmanagers=$(api_get "http://prometheus-c3-v2:9090/api/v1/alertmanagers" | jq -r '.data.activeAlertmanagers[]?.url' 2>/dev/null)
log "Alertmanager(s) of Prometheus: $alertmanagers"
if ! echo "$alertmanagers" | grep -q "alertmanager-c3-v2:9093"
then
    logerror "❌ Prometheus does not send its alerts to alertmanager-c3-v2:9093"
    exit 1
fi
log "✅ Prometheus sends its alerts to alertmanager-c3-v2:9093"

log "Step 2: topic orders, 3 partitions with 3 replicas"
playground topic create --topic orders --nb-partitions 3 --replication-factor 3
playground topic produce -t orders --nb-messages 100 --value "order-%g"
if playground control-center alerts --name "$ALERT" --json | jq -e 'length > 0' > /dev/null
then
    logerror "❌ alert $ALERT is already active while all the brokers run"
    exit 1
fi
log "✅ no active alert while all the brokers run"

log "Step 3: broker 3 stops: its replicas are missing, the partitions are under replicated"
playground broker stop --broker 3
if ! playground control-center alerts --name "$ALERT" --wait-for active --max-wait 300
then
    log "Prometheus alerts:"
    api_get "http://prometheus-c3-v2:9090/api/v1/alerts" | jq -c '.data.alerts[]?' 2>/dev/null | head -5
    log "under replicated partitions in Prometheus:"
    api_get "http://prometheus-c3-v2:9090/api/v1/query?query=io_confluent_kafka_server_partition_under_replicated" | jq -c '.data.result[]? | {broker: .metric.kafka_broker_id, value: .value[1]}' 2>/dev/null | head -10
    exit 1
fi

log "Step 4: broker 3 comes back: once the partitions are in sync again, the alert is resolved"
playground broker start --broker 3 --max-wait 180
playground control-center alerts --name "$ALERT" --wait-for resolved --max-wait 300

log "The alerts of Control Center (GET /2.0/alerts/history, the documented REST API: the alerts of the triggers created in its UI)"
api_get "http://control-center:9021/2.0/alerts/history?limit=5" | jq -c '.[]?' 2>/dev/null | head -5 || true

#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# KIP-714 is in Kafka 3.7 (CP 7.7), the Confluent telemetry reporter receives the pushed metrics for Control Center from CP 8.0
if ! version_gt $TAG_BASE "7.99.99"
then
    logwarn "client metrics pushed to the brokers and sent to Control Center need CP 8.0 or later"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example reads the client metrics in the Prometheus of Control Center of the plaintext environment"
    exit 111
fi

# Control Center: its Prometheus (prometheus-c3-v2) receives the metrics of the brokers, and the client metrics the brokers got
# (environment/plaintext/docker-compose.yml: confluent.telemetry.external.client.metrics.push.enabled=true on the brokers)
export ENABLE_CONTROL_CENTER=true
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}"

CLIENT_ID="kdp-producer"
SUBSCRIPTION="kdp-producers"


# the series of the producer metrics pushed by client.id $1: the broker labels them with client_external_client_id
# (and client_external_client_instance_id, client_software_name / version, client_external_principal…). grep '^{':
# playground container exec prints its log line on stdout too
function prometheus_producer_series () {
    playground container exec -c connect --command "curl -s -G http://prometheus-c3-v2:9090/api/v1/series --data-urlencode 'match[]={__name__=~\"org_apache_kafka_producer_.*\",client_external_client_id=\"$1\"}'" 2>/dev/null \
        | grep '^{' | jq -r '.data[]? | "\(.__name__) client_id=\(.client_external_client_id) instance=\(.client_external_client_instance_id) software=\(.client_software_name) \(.client_software_version) principal=\(.client_external_principal)"' 2>/dev/null || true
}

log "Step 1: a client metrics subscription: the request metrics of the producers whose client.id is $CLIENT_ID, pushed every 5 seconds"
playground client-metrics create --name "$SUBSCRIPTION" \
    --metric org.apache.kafka.producer.request.total \
    --metric org.apache.kafka.producer.request.latency.avg \
    --interval-ms 5000 \
    --match "client_id=$CLIENT_ID"
if ! playground client-metrics list | grep -qx "$SUBSCRIPTION"
then
    logerror "❌ subscription $SUBSCRIPTION is not in playground client-metrics list"
    exit 1
fi
log "✅ subscription $SUBSCRIPTION created"


log "Step 2: a Java producer with client.id=$CLIENT_ID, in the background for 4 minutes (10 records per second): it gets the subscription and pushes its metrics"
playground topic produce -t orders --value "order-%g" --throughput 10 --duration 240s --background \
    --producer-property "client.id=$CLIENT_ID"

log "Step 3: the metrics pushed by $CLIENT_ID reach Prometheus of Control Center (the Confluent telemetry reporter of the broker is the receiver)"
MAX_WAIT=240
CUR_WAIT=0
while true
do
    series=$(prometheus_producer_series "$CLIENT_ID")
    if [ -n "$series" ]
    then
        log "✅ producer metrics of $CLIENT_ID in Prometheus:"
        echo "$series" | head -5
        break
    fi
    sleep 10
    CUR_WAIT=$(( CUR_WAIT+10 ))
    if [ $CUR_WAIT -ge $MAX_WAIT ]
    then
        logerror "❌ no producer metric of $CLIENT_ID in Prometheus after $MAX_WAIT seconds"
        log "the producer metrics in Prometheus (any client):"
        playground container exec -c connect --command "curl -s -G http://prometheus-c3-v2:9090/api/v1/series --data-urlencode 'match[]={__name__=~\"org_apache_kafka_producer_.*\"}'" 2>/dev/null | head -c 2000
        playground topic produce -t orders --stop || true
        exit 1
    fi
done

log "Step 4: delete the subscription"
playground topic produce -t orders --stop
playground client-metrics delete --name "$SUBSCRIPTION"
if playground client-metrics list | grep -qx "$SUBSCRIPTION"
then
    logerror "❌ subscription $SUBSCRIPTION is still listed after the delete"
    exit 1
fi
log "✅ subscription $SUBSCRIPTION deleted"

#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "7.3.99"; then
    logwarn "The self-managed source cluster of this example runs in KRaft mode: CP 7.4 or later is required"
    exit 111
fi

export CONFLUENT_GATEWAY_TAG=${CONFLUENT_GATEWAY_TAG:-1.4.0}

playground start-environment --environment ccloud --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# BOOTSTRAP_SERVERS, CLOUD_KEY and CLOUD_SECRET of the Confluent Cloud cluster: written by start-environment (a subprocess)
source "${DIR}/../../.ccloud/env.delta"

# the client application: a console producer / consumer in broker1 whose only Kafka address is the route of the
# gateway, with the gateway credentials of alice (client/alice.properties); it never changes in this script
GATEWAY_BOOTSTRAP="gateway:19092"
TOPIC="client-switchover-orders"

function cleanup_cloud_resources {
    set +e
    log "🧹 Deleting topic $TOPIC in Confluent Cloud"
    playground topic delete --topic "$TOPIC"
    set -e
}
trap cleanup_cloud_resources EXIT

# 10 records $1-<n> produced by the client application through the gateway
# (playground topic produce --bootstrap-server is not available with the ccloud environment)
function produce_through_gateway () {
    seq -f "$1-%g" 10 | docker exec -i broker1 kafka-console-producer --bootstrap-server "$GATEWAY_BOOTSTRAP" \
        --topic "$TOPIC" --producer.config /tmp/alice.properties --producer-property acks=all
}

# number of records of the topic in the self-managed cluster containing $1, read directly from broker1
function count_in_onprem () {
    docker exec broker1 kafka-console-consumer --bootstrap-server broker1:9092 --topic "$TOPIC" --from-beginning \
        --timeout-ms 15000 2>/dev/null | grep -c "$1" || true
}

# number of records of the topic in the Confluent Cloud cluster containing $1, read directly from the cluster
function count_in_ccloud () {
    playground topic consume --topic "$TOPIC" --grep "$1" --count 2>/dev/null | tail -1
}

# waits up to 60 seconds until the cluster $1 (onprem or ccloud) contains $3 records containing $2
function wait_count () {
    cluster="$1"
    pattern="$2"
    expected="$3"
    nb=""
    for i in $(seq 1 12)
    do
        nb=$(count_in_$cluster "$pattern")
        if [ "$nb" == "$expected" ]
        then
            log "✅ $expected records $pattern-* in topic $TOPIC of the $cluster cluster"
            return 0
        fi
        sleep 5
    done
    logerror "❌ expected $expected records $pattern-* in topic $TOPIC of the $cluster cluster, found ${nb:-none}"
    exit 1
}

playground container cp --source "${DIR}/client/alice.properties" --destination broker1:/tmp/alice.properties

log "⏳ Waiting for the route switchover-route of Confluent Gateway to serve the self-managed cluster (broker1)"
playground container logs -c gateway --wait-for-log "gateway=switchover-route-route, upstream=.broker1:9092" --max-wait 180

log "Create topic $TOPIC in the self-managed cluster and in Confluent Cloud"
log "   (the gateway does not create topics nor replicate data: \"The destination Kafka cluster must already have the topics that clients produce to and consume from\")"
docker exec broker1 kafka-topics --bootstrap-server broker1:9092 --create --topic "$TOPIC" --partitions 1 --replication-factor 1
set +e
playground topic delete --topic "$TOPIC"
sleep 3
set -e
playground topic create --topic "$TOPIC" --nb-partitions 1

log "📤 Produce 10 records before-switchover-* through the gateway ($GATEWAY_BOOTSTRAP, user alice)"
produce_through_gateway "before-switchover"

log "🔎 The records landed in the self-managed cluster (read directly from broker1)"
wait_count onprem "before-switchover" 10

log "🔎 ... and not in Confluent Cloud"
nb=$(count_in_ccloud "before-switchover")
if [ "$nb" != "0" ]
then
    logerror "❌ expected no record before-switchover-* in topic $TOPIC of Confluent Cloud, found ${nb:-none}"
    exit 1
fi
log "✅ no record before-switchover-* in topic $TOPIC of Confluent Cloud"

log "🔢 Broker IDs advertised by the Confluent Cloud cluster: the nodeIdRanges of its streaming domain (port-based broker identification)"
playground container cp --source "${DIR}/../../.ccloud/ak-tools-ccloud.delta" --destination broker1:/tmp/ccloud.properties
node_ids=$(playground container exec -c broker1 --command "kafka-broker-api-versions --bootstrap-server $BOOTSTRAP_SERVERS --command-config /tmp/ccloud.properties" 2>/dev/null | grep -oE '\(id: [0-9]+' | grep -oE '[0-9]+' | sort -n | uniq)
if [ -z "$node_ids" ]
then
    logerror "❌ could not read the broker IDs of the Confluent Cloud cluster $BOOTSTRAP_SERVERS"
    exit 1
fi
node_id_start=$(echo "$node_ids" | head -1)
node_id_end=$(echo "$node_ids" | tail -1)
log "   broker IDs: $(echo $node_ids) → nodeIdRanges start $node_id_start, end $node_id_end"

log "🔑 Gateway configuration after the switchover: generated/gateway-ccloud.yaml, and the file secret store mapping alice to the API key of the cluster"
mkdir -p "${DIR}/gateway/generated/secrets"
sed -e "s|:BOOTSTRAP_SERVERS:|$BOOTSTRAP_SERVERS|g" \
    -e "s|__NODE_ID_START__|$node_id_start|g" \
    -e "s|__NODE_ID_END__|$node_id_end|g" \
    "${DIR}/gateway/gateway-ccloud-template.yaml" > "${DIR}/gateway/generated/gateway-ccloud.yaml"
printf '%s:%s' "$CLOUD_KEY" "$CLOUD_SECRET" > "${DIR}/gateway/generated/secrets/alice"
# read by the gateway user of the container (gitignored folder, deleted by stop.sh)
chmod 644 "${DIR}/gateway/generated/secrets/alice"

log "🔀 Switch the route switchover-route to Confluent Cloud: GATEWAY_CONFIG_FILE=/opt/gateway/generated/gateway-ccloud.yaml (streamingDomain ccloud, clusterAuth SASL/PLAIN with the API key)"
log "   (Trial mode has no hot reload: \"In Trial mode, or if Confluent Gateway keeps the current configuration, stop and restart the Confluent Gateway container so that it loads the updated route\")"
playground container set-environment-variables -c gateway --env "GATEWAY_CONFIG_FILE: /opt/gateway/generated/gateway-ccloud.yaml"
playground container logs -c gateway --wait-for-log "gateway=switchover-route-route, upstream=.$BOOTSTRAP_SERVERS" --max-wait 180

log "📤 Produce 10 records after-switchover-* through the gateway, same client configuration ($GATEWAY_BOOTSTRAP, user alice)"
produce_through_gateway "after-switchover"

log "🔎 The new records landed in Confluent Cloud"
wait_count ccloud "after-switchover" 10

log "🔎 ... and not in the self-managed cluster"
nb=$(count_in_onprem "after-switchover")
if [ "$nb" != "0" ]
then
    logerror "❌ expected no record after-switchover-* in topic $TOPIC of the self-managed cluster, found ${nb:-none}"
    exit 1
fi
log "✅ no record after-switchover-* in topic $TOPIC of the self-managed cluster"

log "📥 Consume through the gateway with the same client configuration: the client reads the Confluent Cloud topic"
nb=$(docker exec broker1 kafka-console-consumer --bootstrap-server "$GATEWAY_BOOTSTRAP" --topic "$TOPIC" --from-beginning \
    --consumer.config /tmp/alice.properties --timeout-ms 30000 2>/dev/null | grep -c "after-switchover" || true)
if [ "$nb" != "10" ]
then
    logerror "❌ expected 10 records after-switchover-* through the gateway, got ${nb:-none}"
    exit 1
fi
log "✅ 10 records after-switchover-* consumed through the gateway after the switchover"

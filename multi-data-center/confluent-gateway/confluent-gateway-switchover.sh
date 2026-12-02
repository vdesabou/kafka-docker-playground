#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# "Confluent Gateway is now available as an add-on to Confluent Platform 8.4" (Confluent Platform 8.4 release notes)
if ! version_gt $TAG_BASE "8.3.99"
then
    logwarn "Confluent Gateway is an add-on to Confluent Platform 8.4 or later"
    exit 111
fi

# always the mdc-plaintext environment (two clusters, us and europe): CI exports PLAYGROUND_ENVIRONMENT=plaintext for
# every test
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]] || [[ "$PLAYGROUND_ENVIRONMENT" == "ccloud" ]]
then
    logwarn "this example runs Confluent Gateway in docker in front of the two clusters of the mdc-plaintext environment"
    exit 111
fi

export CONFLUENT_GATEWAY_TAG=${CONFLUENT_GATEWAY_TAG:-1.4.0}

playground start-environment --environment mdc-plaintext --docker-compose-override-file "${PWD}/docker-compose.mdc-plaintext.yml"

# the client application: a console producer / consumer in connect-us whose only Kafka address is the route of the
# gateway, it never changes in this script
GATEWAY_BOOTSTRAP="gateway:19092"
TOPIC="gw-orders"

# 10 records $1-<n> produced through the gateway; $2: the cluster behind the route (us or europe), for the checks that
# playground topic produce runs before (topic exists, schema): only the console producer uses the gateway
function produce_through_gateway () {
    playground topic produce --cluster "$2" --topic "$TOPIC" --nb-messages 10 --value "$1-%g" \
        --bootstrap-server "$GATEWAY_BOOTSTRAP" --producer-property acks=all
}

# number of records of the topic $TOPIC in the cluster $1 (us or europe) containing $2, read directly from the cluster
function count_in_cluster () {
    playground topic consume --cluster "$1" --topic "$TOPIC" --grep "$2" --count 2>/dev/null | tail -1
}

# waits up to 60 seconds until the topic in the cluster $1 contains $3 records containing $2
function wait_count_in_cluster () {
    cluster="$1"
    pattern="$2"
    expected="$3"
    nb=""
    for i in $(seq 1 12)
    do
        nb=$(count_in_cluster "$cluster" "$pattern")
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

log "⏳ Waiting for the route switchover-route of Confluent Gateway to serve the us cluster"
playground container logs -c gateway --wait-for-log "gateway=switchover-route-route, upstream=.broker-us:9092" --max-wait 180

log "🩺 Liveness of Confluent Gateway (admin endpoint http://gateway:9190/livez)"
http_code=$(playground container exec -c connect-us --command "curl -s -o /dev/null -w '%{http_code}' http://gateway:9190/livez" | tail -1)
if [ "$http_code" != "200" ]
then
    logerror "❌ http://gateway:9190/livez returned HTTP $http_code"
    exit 1
fi
log "✅ http://gateway:9190/livez: HTTP 200"

log "Create topic $TOPIC in the us cluster"
playground topic create --cluster us --topic $TOPIC --nb-partitions 1

log "Replicate $TOPIC from us to europe with a cluster link (the gateway does not replicate data)"
playground cluster-link create --cluster europe --link gw-link \
    --config bootstrap.servers=broker-us:9092 \
    --config metadata.max.age.ms=5000
playground cluster-link list --cluster europe --link gw-link --wait-for-state ACTIVE
playground cluster-link mirror create --cluster europe --link gw-link --mirror-topic $TOPIC
playground cluster-link mirror describe --cluster europe --topic $TOPIC --wait-for-state ACTIVE

log "📤 Produce 10 records before-switchover-* through the gateway ($GATEWAY_BOOTSTRAP)"
produce_through_gateway "before-switchover" us

log "🔎 The records landed in the us cluster (read directly from broker-us)"
wait_count_in_cluster us "before-switchover" 10

log "🔎 ... and were mirrored to the europe cluster by the cluster link"
wait_count_in_cluster europe "before-switchover" 10

log "⬆️ Promote the mirror topic in europe: it waits until it caught up with us, then makes it writable"
playground cluster-link mirror promote --cluster europe --topic $TOPIC
playground cluster-link mirror describe --cluster europe --topic $TOPIC --wait-for-state STOPPED

log "🔀 Switch the route switchover-route to the europe cluster: GATEWAY_CONFIG_FILE=/opt/gateway/gateway-europe.yaml, whose only change is streamingDomain.name: europe"
log "   (Trial mode has no hot reload: \"In Trial mode, or if Confluent Gateway keeps the current configuration, restart the container so that it loads the updated route\")"
# PLAYGROUND_CLUSTER: on mdc-plaintext, the command needs a cluster even for a container of neither (the gateway)
PLAYGROUND_CLUSTER=us playground container set-environment-variables -c gateway --env "GATEWAY_CONFIG_FILE: /opt/gateway/gateway-europe.yaml"
playground container logs -c gateway --wait-for-log "gateway=switchover-route-route, upstream=.broker-europe:9092" --max-wait 180

log "📤 Produce 10 records after-switchover-* through the gateway, same client configuration ($GATEWAY_BOOTSTRAP)"
produce_through_gateway "after-switchover" europe

log "🔎 The new records landed in the europe cluster"
wait_count_in_cluster europe "after-switchover" 10

log "🔎 ... and not in the us cluster"
nb=$(count_in_cluster us "after-switchover")
if [ "$nb" != "0" ]
then
    logerror "❌ expected no record after-switchover-* in topic $TOPIC of the us cluster, found ${nb:-none}"
    exit 1
fi
log "✅ no record after-switchover-* in topic $TOPIC of the us cluster"

log "📥 Consume through the gateway: the client sees the 20 records of the europe cluster (10 mirrored + 10 new)"
nb=$(playground topic consume --cluster europe --topic "$TOPIC" --bootstrap-server "$GATEWAY_BOOTSTRAP" --grep "switchover" --count 2>/dev/null | tail -1 || true)
if [ "$nb" != "20" ]
then
    logerror "❌ expected 20 records through the gateway, got ${nb:-none}"
    exit 1
fi
log "✅ 20 records consumed through the gateway after the switchover"

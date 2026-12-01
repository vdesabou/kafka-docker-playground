#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# source-initiated links between two Confluent Platform clusters: CP 7.8.0 or later on both sides (Cluster Linking docs,
# "Confluent Platform 7.8.0 or later (source-initiated link)"; to Confluent Cloud: CP 7.1.0)
if ! version_gt $TAG_BASE "7.7.99"; then
    logwarn "a source-initiated cluster link between two Confluent Platform clusters needs CP 7.8.0 or later"
    exit 111
fi

playground start-environment --environment mdc-plaintext --docker-compose-override-file "${PWD}/docker-compose.mdc-plaintext-both-ways.yml"

LINK=source-initiated-link

function cleanup () {
    set +e
    playground debug block-traffic --container broker-europe --destination broker-us --port 9092 --action stop > /dev/null 2>&1
}
trap cleanup EXIT

log "The source cluster (us) is behind a firewall: the destination cluster (europe) cannot open a connection to it"
log "Block the connections opened by broker-europe to broker-us:9092 (the replies to the connections opened by us still go through)"
playground debug block-traffic --container broker-europe --destination broker-us --port 9092 --action start

log "Check: broker-europe cannot reach broker-us:9092"
set +e
playground container exec --container broker-europe --command "timeout 20 kafka-broker-api-versions --bootstrap-server broker-us:9092 > /dev/null 2>&1"
rc=$?
set -e
if [ $rc -eq 0 ]
then
    logerror "❌ broker-europe can still reach broker-us:9092, the block did not work"
    exit 1
fi
log "✅ broker-europe cannot reach broker-us:9092"

log "Create topic demo on us and send 20 records"
playground topic create --cluster us --topic demo --nb-partitions 1
playground topic produce --cluster us --topic demo --nb-messages 20 --value "us_sale_%g"

log "1/2 Create the destination half of the link first, on europe: link.mode=DESTINATION + connection.mode=INBOUND, with the cluster id of the source. No bootstrap.servers: europe waits for us to connect"
log "--source-cluster us: the cluster id of us is found for you and passed as --cluster-id"
playground cluster-link create --cluster europe --link $LINK \
    --config link.mode=DESTINATION \
    --config connection.mode=INBOUND \
    --source-cluster us

log "2/2 Create the source half of the link, on us: link.mode=SOURCE + connection.mode=OUTBOUND, with the bootstrap.servers of the destination. us opens the connection to europe"
playground cluster-link create --cluster us --link $LINK \
    --config link.mode=SOURCE \
    --config connection.mode=OUTBOUND \
    --config bootstrap.servers=broker-europe:9092 \
    --source-cluster europe

log "The two halves of the link"
playground cluster-link list --cluster europe --link $LINK --wait-for-state ACTIVE
playground cluster-link list --cluster us --link $LINK

log "Create the mirror topic demo on europe (mirror topics are always created on the destination)"
MAX_WAIT=120
CUR_WAIT=0
until playground cluster-link mirror create --cluster europe --link $LINK --mirror-topic demo
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [ $CUR_WAIT -ge $MAX_WAIT ]
    then
        logerror "❌ could not create mirror topic demo on europe after $MAX_WAIT seconds: is the source half of the link connected?"
        playground cluster-link describe --cluster europe --link $LINK || true
        exit 1
    fi
    log "the source half of the link is not connected yet, retrying in 5 seconds"
done

log "The 20 records of us are in mirror topic demo of europe"
playground topic consume --cluster europe --topic demo --min-expected-messages 20 --timeout 120

log "Records produced now are mirrored too"
playground topic produce --cluster us --topic demo --nb-messages 10 --value "us_sale_after_link_%g"
playground topic consume --cluster europe --topic demo --min-expected-messages 30 --timeout 120

log "Check again: broker-europe still cannot reach broker-us:9092, every connection of the link was opened by us"
set +e
playground container exec --container broker-europe --command "timeout 20 kafka-broker-api-versions --bootstrap-server broker-us:9092 > /dev/null 2>&1"
rc=$?
set -e
if [ $rc -eq 0 ]
then
    logerror "❌ broker-europe can reach broker-us:9092: the test does not prove a source-initiated link"
    exit 1
fi
log "✅ the 30 records were mirrored to europe while europe could not reach us"

playground cluster-link mirror describe --cluster europe --topic demo --wait-for-state ACTIVE

set +e
log "Delete the mirror topic, then the destination half and the source half of the link"
playground topic delete --cluster europe --topic demo
playground cluster-link delete --cluster europe --link $LINK
playground cluster-link delete --cluster us --link $LINK

exit 0

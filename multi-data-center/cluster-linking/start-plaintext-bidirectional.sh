#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "7.4.99"; then
    logwarn "Bidirectional cluster links (link.mode=BIDIRECTIONAL) need CP 7.5 or later"
    exit 111
fi

playground start-environment --environment mdc-plaintext --docker-compose-override-file "${PWD}/docker-compose.mdc-plaintext-both-ways.yml"

LINK=bidirectional-link

log "Active-active: topic orders on both clusters, written by the producers of each region"
playground topic create --cluster us --topic orders --nb-partitions 1
playground topic create --cluster europe --topic orders --nb-partitions 1

log "Create the cluster link $LINK on both clusters: same name, link.mode=BIDIRECTIONAL on both"
log "The prefix of each half names the mirror topics it creates on its own cluster after the remote cluster: europe.orders on us, us.orders on europe. Without it, the two orders topics would clash"
playground cluster-link create --cluster us --link $LINK \
    --config link.mode=BIDIRECTIONAL \
    --config bootstrap.servers=broker-europe:9092 \
    --config cluster.link.prefix=europe. \
    --config metadata.max.age.ms=5000
playground cluster-link create --cluster europe --link $LINK \
    --config link.mode=BIDIRECTIONAL \
    --config bootstrap.servers=broker-us:9092 \
    --config cluster.link.prefix=us. \
    --config metadata.max.age.ms=5000

playground cluster-link list --cluster us --link $LINK --wait-for-state ACTIVE
playground cluster-link list --cluster europe --link $LINK --wait-for-state ACTIVE

log "Create the mirror topics: with a prefix, the mirror topic name starts with the prefix and --source-topic is required"
playground cluster-link mirror create --cluster europe --link $LINK --mirror-topic us.orders --source-topic orders
playground cluster-link mirror create --cluster us --link $LINK --mirror-topic europe.orders --source-topic orders

log "Produce 10 records to orders in each region"
playground topic produce --cluster us --topic orders --nb-messages 10 --value "us_order_%g"
playground topic produce --cluster europe --topic orders --nb-messages 10 --value "europe_order_%g"

log "us -> europe: the 10 records of us are in mirror topic us.orders of europe"
playground topic consume --cluster europe --topic us.orders --min-expected-messages 10 --timeout 120

log "europe -> us: the 10 records of europe are in mirror topic europe.orders of us"
playground topic consume --cluster us --topic europe.orders --min-expected-messages 10 --timeout 120

log "No loop: the mirror topics are not mirrored back (no us.europe.orders on europe, no europe.us.orders on us)"
for cluster in us europe
do
    topics=$(playground topic list --cluster $cluster 2>/dev/null)
    echo "$topics" | grep -E "orders" || true
    if echo "$topics" | grep -q -E "(us\.europe\.|europe\.us\.)"
    then
        logerror "❌ a mirror topic was mirrored back on $cluster"
        exit 1
    fi
done
log "✅ each region has its own orders and the mirror of the other region, nothing more"

log "Mirror topics on each cluster: state and lag"
playground cluster-link mirror describe --cluster europe --topic us.orders --wait-for-state ACTIVE
playground cluster-link mirror describe --cluster us --topic europe.orders --wait-for-state ACTIVE

log "A mirror topic is read-only: producing to us.orders on europe fails"
set +e
playground topic produce --cluster europe --topic us.orders --nb-messages 1 --value "should_fail_%g" \
    --producer-property delivery.timeout.ms=15000 --producer-property request.timeout.ms=10000 > /tmp/cluster-linking-bidirectional-produce.log 2>&1
rc=$?
set -e
grep -E "Exception|Error" /tmp/cluster-linking-bidirectional-produce.log | head -3 || true
if [ $rc -eq 0 ]
then
    logerror "❌ producing to mirror topic us.orders on europe should fail"
    exit 1
fi
log "✅ producing to mirror topic us.orders on europe failed, as expected"

set +e
log "Delete the mirror topics and both halves of the cluster link"
playground topic delete --cluster europe --topic us.orders
playground topic delete --cluster us --topic europe.orders
playground cluster-link delete --cluster europe --link $LINK
playground cluster-link delete --cluster us --link $LINK

exit 0

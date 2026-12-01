#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# automatic observer promotion (observerPromotionPolicy) and the replica placement version 2: CP 6.1
if ! version_gt $TAG_BASE "6.0.99"
then
    logwarn "automatic observer promotion (replica placement version 2) needs CP 6.1 or later"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example needs the 3 brokers of the plaintext environment, with a broker.rack each"
    exit 111
fi

# brokers 1 and 2 in rack west, broker 3 in rack east (docker-compose.plaintext.yml)
export ENABLE_KAFKA_NODES=true
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# field $2 (Leader, Replicas, Isr, Observers) of partition 0 of topic $1, from playground topic describe
function partition_field () {
    playground topic describe --topic "$1" 2>/dev/null | grep "Partition: 0" | grep -o -E "$2: [^[:space:]]*" | head -1 | awk '{print $2}'
}

# broker list $1 sorted: kafka-topics does not always print the ISR in the same order
function sorted () {
    echo "$1" | tr ',' '\n' | sort -n | paste -sd, -
}

# wait until field $2 of partition 0 of topic $1 is $3 (a broker list, in any order)
function wait_for_partition_field () {
    MAX_WAIT=${4:-90}
    CUR_WAIT=0
    while true
    do
        value=$(partition_field "$1" "$2")
        if [ "$(sorted "$value")" == "$(sorted "$3")" ]
        then
            log "✅ topic $1 partition 0: $2 is $3"
            break
        fi
        sleep 3
        CUR_WAIT=$(( CUR_WAIT+3 ))
        if [ $CUR_WAIT -ge $MAX_WAIT ]
        then
            logerror "❌ topic $1 partition 0: $2 is '$value' after $MAX_WAIT seconds, expected $3"
            playground topic describe --topic "$1"
            exit 1
        fi
    done
}

log "Step 1: 3 brokers in 2 regions (racks)"
playground broker describe
playground broker health --wait-healthy --max-wait 120

log "Step 2: topics with 2 synchronous replicas in west and 1 observer (asynchronous replica) in east"
log "orders: observerPromotionPolicy under-min-isr (the default of version 2)"
cat "${DIR}/placement-orders.json"
playground topic create --topic orders --replica-placement "${DIR}/placement-orders.json" --config min.insync.replicas=2
log "payments: observerPromotionPolicy leader-is-observer (the behaviour of version 1: no automatic promotion)"
playground topic create --topic payments --replica-placement "${DIR}/placement-payments.json" --config min.insync.replicas=2

for topic in orders payments
do
    playground topic describe --topic $topic
    wait_for_partition_field $topic Observers 3
    wait_for_partition_field $topic Isr "$(partition_field $topic Replicas | cut -d, -f1-2)"
done

playground topic produce -t orders --nb-messages 100 --value "order-%g"
playground topic produce -t payments --nb-messages 100 --value "payment-%g"

log "Step 3: a broker of west crashes: the ISR (1 broker) is below min.insync.replicas=2"
leader=$(partition_field orders Leader)
if [ "$leader" == "1" ]
then
    follower=2
else
    follower=1
fi
playground broker stop --broker $follower --kill

log "orders: the observer (broker 3) is promoted into the ISR automatically, acks=all producers keep working"
wait_for_partition_field orders Isr "$(echo "$leader,3")"
playground topic describe --topic orders
playground topic produce -t orders --nb-messages 100 --value "order-while-west-is-degraded-%g"

log "payments: the observer is not promoted (leader-is-observer), the ISR stays at 1 broker"
sleep 10
playground topic describe --topic payments
isr=$(partition_field payments Isr)
if [[ "$isr" == *3* ]]
then
    logerror "❌ the observer of payments was promoted into the ISR ($isr) with observerPromotionPolicy leader-is-observer"
    exit 1
fi
log "✅ payments partition 0: Isr is $isr, the observer was not promoted"
log "An acks=all producer to payments fails with NOT_ENOUGH_REPLICAS"
set +e
playground topic produce -t payments --nb-messages 1 --value "payment-rejected-%g" \
    --producer-property delivery.timeout.ms=15000 --producer-property request.timeout.ms=10000 > /tmp/mrc-payments-produce.log 2>&1
rc=$?
set -e
grep -E "NotEnoughReplicasException" /tmp/mrc-payments-produce.log | head -1 || true
if [ $rc -eq 0 ] || ! grep -q "NotEnoughReplicasException" /tmp/mrc-payments-produce.log
then
    logerror "❌ the acks=all producer to payments should fail with NotEnoughReplicasException (exit code $rc)"
    cat /tmp/mrc-payments-produce.log
    exit 1
fi
log "✅ the acks=all producer to payments failed with NotEnoughReplicasException"

log "Step 4: broker $follower comes back: once caught up it rejoins the ISR, and the observer of orders is demoted"
playground broker start --broker $follower --no-wait
wait_for_partition_field orders Isr "$(partition_field orders Replicas | cut -d, -f1-2)" 180
playground topic describe --topic orders

log "Step 5: region west goes down (brokers 1 and 2): only the observer of east is left"
playground broker stop --broker 1 --kill
playground broker stop --broker 2 --kill
log "Both topics are offline: the observer was not in the ISR when the region went down, so even under-min-isr cannot promote it"
for topic in orders payments
do
    wait_for_partition_field $topic Leader none
    playground topic describe --topic $topic
done

log "Manual failover to east: unclean leader election, the observer becomes the leader"
for topic in orders payments
do
    playground topic elect-leader --topic $topic --unclean
    wait_for_partition_field $topic Leader 3
done
playground topic describe --topic orders

log "Only 1 replica is left in the ISR: acks=1 producers work (acks=all would need min.insync.replicas=1)"
playground topic produce -t orders --nb-messages 10 --value "order-in-east-%g" --producer-property acks=1
playground topic get-number-records --topic orders

log "Step 6: region west comes back"
playground broker start --broker 1 --no-wait
playground broker start --broker 2 --no-wait
wait_for_partition_field orders Isr "$(partition_field orders Replicas | cut -d, -f1-2)" 240
playground broker health --wait-healthy --max-wait 240
playground topic describe --topic orders
playground topic consume --topic orders --min-expected-messages 210 --timeout 120

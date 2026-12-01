#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "7.99.99"
then
    logwarn "Eligible Leader Replicas (KIP-966) need CP 8.0 or later (Apache Kafka 4.0)"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example needs the 3 brokers of the plaintext environment"
    exit 111
fi

# brokers 1, 2 and 3 (same as playground run --enable-multiple-brokers)
export ENABLE_KAFKA_NODES=true
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}"

# field $2 (Leader, Replicas, Isr, Elr, LastKnownElr, Offline) of partition 0 of topic $1, from playground topic describe
function partition_field () {
    playground topic describe --topic "$1" 2>/dev/null | grep "Partition: 0" | grep -o -E "$2: [^[:space:]]*" | head -1 | awk '{print $2}'
}

# broker list $1 sorted: kafka-topics does not always print the replicas in the same order
function sorted () {
    echo "$1" | tr ',' '\n' | sort -n | paste -sd, -
}

# wait until field $2 of partition 0 of topic $1 is $3 (a broker list in any order, "" for empty, none for no leader)
function wait_for_partition_field () {
    MAX_WAIT=${4:-90}
    CUR_WAIT=0
    while true
    do
        value=$(partition_field "$1" "$2")
        if [ "$(sorted "$value")" == "$(sorted "$3")" ]
        then
            log "✅ topic $1 partition 0: $2 is '${3}'"
            break
        fi
        sleep 3
        CUR_WAIT=$(( CUR_WAIT+3 ))
        if [ $CUR_WAIT -ge $MAX_WAIT ]
        then
            logerror "❌ topic $1 partition 0: $2 is '$value' after $MAX_WAIT seconds, expected '$3'"
            playground topic describe --topic "$1"
            exit 1
        fi
    done
}

# the partition 0 of topic $1 has no leader during $2 seconds (no election happens)
function assert_stays_offline () {
    sleep "$2"
    leader=$(partition_field "$1" Leader)
    if [ "$leader" != "none" ]
    then
        logerror "❌ topic $1 partition 0 got leader $leader, expected none"
        playground topic describe --topic "$1"
        exit 1
    fi
    log "✅ topic $1 partition 0 still has no leader after $2 seconds"
}

function elr_level () {
    playground broker feature get --feature eligible.leader.replicas.version 2>/dev/null | awk '$1 == "eligible.leader.replicas.version" {print $2}'
}

# the 2 replicas of topic $1: LEADER (the preferred leader) and FOLLOWER. Replication factor 2 on 3 brokers: the third
# broker stays up when both replicas are down, and answers playground topic describe
function replicas_of () {
    replicas=$(partition_field "$1" Replicas)
    LEADER=$(echo "$replicas" | cut -d, -f1)
    FOLLOWER=$(echo "$replicas" | cut -d, -f2)
}

# the scenario on topic $1: the follower stops, then the leader. $2: empty for a clean shutdown (playground broker stop,
# controlled shutdown), --kill for an unclean one (a crash)
function lose_the_partition () {
    topic="$1"
    how="$2"
    replicas_of "$topic"
    log "topic $topic: leader $LEADER, follower $FOLLOWER, min.insync.replicas=2"

    log "broker $FOLLOWER (the follower) stops ${how:-cleanly}: the ISR (1) is below min.insync.replicas"
    playground broker stop --broker $FOLLOWER $how
    wait_for_partition_field $topic Isr "$LEADER"
    playground topic describe --topic $topic

    log "broker $LEADER (the leader, last member of the ISR) stops ${how:-cleanly}: the partition has no leader"
    playground broker stop --broker $LEADER $how
    wait_for_partition_field $topic Leader none
    playground topic describe --topic $topic
}

log "Step 1: ELR is enabled by default on new clusters since Apache Kafka 4.1"
playground broker feature get
level=$(elr_level)
if [ -z "$level" ] || [ "$level" == "0" ]
then
    log "eligible.leader.replicas.version is '${level}': enable it"
    playground broker feature upgrade --feature eligible.leader.replicas.version=1
fi
playground broker health --wait-healthy --max-wait 120

log "Step 2: topic orders, replication factor 2, min.insync.replicas=2, 100 records (acks=all)"
playground topic create --topic orders --nb-partitions 1 --replication-factor 2 --config min.insync.replicas=2
playground topic produce -t orders --nb-messages 100 --value "order-%g"
playground topic describe --topic orders

log "Step 3: with ELR, the follower then the leader stop cleanly (controlled shutdown)"
lose_the_partition orders
# the follower left the ISR while the ISR was below min.insync.replicas: it is an eligible leader replica
wait_for_partition_field orders Elr "$(sorted "$FOLLOWER,$LEADER")"

log "Step 4: broker $FOLLOWER (in the ELR) comes back: the controller elects it, no unclean election and no data loss"
playground broker start --broker $FOLLOWER --no-wait
wait_for_partition_field orders Leader "$FOLLOWER" 120
playground topic describe --topic orders
log "ELR elections of the controller (kafka.controller:type=ControllerStats,name=ElectionFromEligibleLeaderReplicasPerSec, display only)"
playground get-jmx-metrics -c controller --mbean "kafka.controller:type=ControllerStats,name=ElectionFromEligibleLeaderReplicasPerSec" 2>/dev/null | grep -E "Count|Value" | head -3 || true

log "broker $LEADER comes back too"
playground broker start --broker $LEADER --no-wait
wait_for_partition_field orders Isr "$(sorted "$LEADER,$FOLLOWER")" 180
playground topic consume --topic orders --min-expected-messages 100 --timeout 120 --max-messages 5

log "Step 5: with ELR, but the brokers crash (--kill, unclean shutdown)"
playground topic create --topic shipments --nb-partitions 1 --replication-factor 2 --config min.insync.replicas=2
playground topic produce -t shipments --nb-messages 100 --value "shipment-%g"
lose_the_partition shipments --kill
wait_for_partition_field shipments Elr "$(sorted "$FOLLOWER,$LEADER")"

log "broker $FOLLOWER comes back after an unclean shutdown: it may have lost records that were not flushed, the controller removes it from the ELR and does not elect it"
playground broker start --broker $FOLLOWER --no-wait
wait_for_partition_field shipments Elr "$LEADER" 120
assert_stays_offline shipments 30
playground topic describe --topic shipments

log "broker $LEADER (the last known leader, LastKnownElr) comes back"
playground broker start --broker $LEADER --no-wait
MAX_WAIT=180
CUR_WAIT=0
while [ "$(partition_field shipments Leader)" == "none" ]
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [ $CUR_WAIT -ge $MAX_WAIT ]
    then
        logerror "❌ topic shipments partition 0 has no leader $MAX_WAIT seconds after the last known leader came back"
        playground topic describe --topic shipments
        exit 1
    fi
done
log "✅ topic shipments partition 0: leader $(partition_field shipments Leader)"
playground topic describe --topic shipments
wait_for_partition_field shipments Isr "$(sorted "$LEADER,$FOLLOWER")" 180
playground topic get-number-records --topic shipments

log "Step 6: the same clean shutdowns without ELR (eligible.leader.replicas.version=0)"
playground broker feature downgrade --feature eligible.leader.replicas.version=0
playground topic create --topic payments --nb-partitions 1 --replication-factor 2 --config min.insync.replicas=2
playground topic produce -t payments --nb-messages 100 --value "payment-%g"
lose_the_partition payments
wait_for_partition_field payments Elr ""

log "broker $FOLLOWER comes back: without ELR it cannot be elected, the partition waits for its last leader"
playground broker start --broker $FOLLOWER --no-wait
assert_stays_offline payments 45

log "broker $LEADER (the last leader) comes back: it is elected"
playground broker start --broker $LEADER --no-wait
wait_for_partition_field payments Leader "$LEADER" 120
wait_for_partition_field payments Isr "$(sorted "$LEADER,$FOLLOWER")" 180
playground topic consume --topic payments --min-expected-messages 100 --timeout 120 --max-messages 5

log "enable ELR again"
playground broker feature upgrade --feature eligible.leader.replicas.version=1

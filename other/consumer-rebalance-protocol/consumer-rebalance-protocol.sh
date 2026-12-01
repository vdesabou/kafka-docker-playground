#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "7.99.99"
then
    logwarn "the consumer rebalance protocol (KIP-848) is generally available from CP 8.0 (Apache Kafka 4.0)"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example only supports the plaintext environment for now"
    exit 111
fi

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# a member of group $1 (protocol $2) with client.id $3, in the background, output in $TMP_DIR/$3.log
function start_member () {
    playground consumer-group consume --topic orders --group "$1" --group-protocol "$2" --from-beginning \
        --consumer-property "client.id=$3" --timeout "${4:-60}" > "$TMP_DIR/$3.log" 2>&1 &
}

# number of different records consumed by the members whose client.id starts with $1
function nb_distinct_records () {
    cat "$TMP_DIR/$1"-*.log 2>/dev/null | grep -o "order-[0-9]*" | sort -u | wc -l | tr -d ' '
}

playground topic create --topic orders --nb-partitions 6
playground topic produce -t orders --nb-messages 600 --value "order-%g"

log "Step 1: two groups on the same topic, 2 members each: orders-classic (group.protocol=classic) and orders-consumer (group.protocol=consumer, KIP-848)"
start_member orders-classic classic classic-1
start_member orders-classic classic classic-2
start_member orders-consumer consumer consumer-1
start_member orders-consumer consumer consumer-2
playground consumer-group describe --group orders-classic --wait-for-members 2 --max-wait 90
playground consumer-group describe --group orders-consumer --wait-for-members 2 --max-wait 90

log "Step 2: the type of each group: classic, or consumer (the broker computes the assignment)"
playground consumer-group list --type > "$TMP_DIR/types.log"
cat "$TMP_DIR/types.log"
if ! grep -iE "^orders-classic[[:space:]]+classic" "$TMP_DIR/types.log" > /dev/null || ! grep -iE "^orders-consumer[[:space:]]+consumer" "$TMP_DIR/types.log" > /dev/null
then
    logerror "❌ expected orders-classic of type classic and orders-consumer of type consumer"
    exit 1
fi
log "✅ orders-classic is a classic group, orders-consumer a consumer group"
playground consumer-group describe --group orders-classic --state
playground consumer-group describe --group orders-consumer --state

log "Step 3: a third member joins each group"
start_member orders-classic classic classic-3
start_member orders-consumer consumer consumer-3
playground consumer-group describe --group orders-classic --wait-for-members 3 --max-wait 90
playground consumer-group describe --group orders-consumer --wait-for-members 3 --max-wait 90
# the members of a consumer group show their epoch and their current / target assignment (--members --verbose)
playground consumer-group describe --group orders-consumer --state

log "Coordinator log lines of the broker about the two groups (classic: PreparingRebalance then a new generation for the whole group; consumer: member epochs)"
# --tail all: without it, --no-follow only returns the last 200 lines, and on CI the telemetry lines push the coordinator
# lines out of them
coordinator_log=$(playground container logs -c broker --no-follow --tail all 2>/dev/null | grep -E "orders-classic|orders-consumer" | grep -v "^\s*at " || true)
if [ -z "$coordinator_log" ]
then
    logerror "❌ no coordinator log line about orders-classic or orders-consumer in the broker log"
    exit 1
fi
echo "$coordinator_log" | tail -30 | cut -c 1-400
# classic: the whole group goes through PreparingRebalance and gets a new generation at each join
if ! echo "$coordinator_log" | grep -q "Preparing to rebalance group orders-classic in state PreparingRebalance" \
    || ! echo "$coordinator_log" | grep -qE "Stabilized group orders-classic generation [3-9]"
then
    logerror "❌ the classic group did not go through PreparingRebalance and a new generation"
    exit 1
fi
# consumer: the coordinator bumps the group epoch and computes the target assignment, never a PreparingRebalance
if ! echo "$coordinator_log" | grep -qE "\[GroupId orders-consumer\] Bumped group epoch to [3-9]" \
    || ! echo "$coordinator_log" | grep -q "\[GroupId orders-consumer\] Computed a new target assignment"
then
    logerror "❌ the consumer group did not bump its epoch and compute a new target assignment"
    exit 1
fi
if echo "$coordinator_log" | grep -q "Preparing to rebalance group orders-consumer"
then
    logerror "❌ the consumer group went through PreparingRebalance: it should use the KIP-848 protocol"
    exit 1
fi
log "✅ classic: PreparingRebalance and a new generation of the whole group at each join; consumer: group epoch bumped and the target assignment computed by the broker, no PreparingRebalance"

log "Step 4: each group consumed the 600 records (some may come twice around a rebalance, none is missing)"
log "Waiting for the members to exit (60 seconds without a record)"
wait
for prefix in classic consumer
do
    nb=$(nb_distinct_records "$prefix")
    log "group orders-$prefix: $nb different records consumed by its members"
    if [ "$nb" -ne 600 ]
    then
        logerror "❌ group orders-$prefix consumed $nb different records, expected 600"
        for f in "$TMP_DIR/$prefix"-*.log
        do
            grep -v "order-" "$f" | head -10
        done
        exit 1
    fi
done
log "✅ both groups consumed the 600 records"

log "Step 5: a classic-only setting with group.protocol=consumer: partition.assignment.strategy is not supported (the broker assigns the partitions)"
set +e
playground consumer-group consume --topic orders --group orders-consumer-bad --group-protocol consumer \
    --consumer-property partition.assignment.strategy=org.apache.kafka.clients.consumer.RoundRobinAssignor --timeout 15 > "$TMP_DIR/bad.log" 2>&1
set -e
grep -v "^\s*at " "$TMP_DIR/bad.log" | grep -iE "partition.assignment.strategy|Exception" | head -5
if ! grep -q "partition.assignment.strategy" "$TMP_DIR/bad.log" || ! grep -qiE "Exception|not supported|cannot" "$TMP_DIR/bad.log"
then
    logerror "❌ the member with partition.assignment.strategy and group.protocol=consumer should be refused"
    cat "$TMP_DIR/bad.log"
    exit 1
fi
log "✅ partition.assignment.strategy is refused with group.protocol=consumer"

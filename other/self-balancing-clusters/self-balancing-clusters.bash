#!/bin/bash
# The Self-Balancing Clusters scenario, sourced after scripts/utils.sh by self-balancing-clusters.sh (plaintext, or
# PLAYGROUND_ENVIRONMENT) and by the variants self-balancing-clusters-<environment>.sh. Not a .sh file: run-tests.sh runs
# every .sh of the folder as an example, and CI can only pass --environment to the connect/ examples.

# Self-Balancing exists since CP 6.0, its KRaft workflow (the tutorial this example follows) needs CP 7.9.0 or later,
# and the playground starts ZooKeeper before CP 8.0 (unless ENABLE_KRAFT): docker-compose.plaintext.yml changes the
# KRaft controller service. Hence CP 8.0, where ZooKeeper is gone (see the README, "Requirements")
if ! version_gt $TAG_BASE "7.99.99"
then
    logwarn "this example runs Self-Balancing with a KRaft controller: CP 8.0 or later (ZooKeeper is the default of the playground before)"
    exit 111
fi

# the environments whose KRaft controllers can reach the brokers (environment/<env>/docker-compose-kraft.yml gives them the
# protocol and the credentials of the inter-broker listener): the balancer runs on the controller
# PLAYGROUND_ENVIRONMENT is set by the script that sources this file
case "$PLAYGROUND_ENVIRONMENT" in
    plaintext|sasl-plain|sasl-scram|sasl-ssl|2way-ssl) ;;
    *)
        logwarn "this example runs on plaintext, sasl-plain, sasl-scram, sasl-ssl and 2way-ssl (the controllers of $PLAYGROUND_ENVIRONMENT can't reach the brokers)"
        exit 111
        ;;
esac

# brokers 1, 2 and 3 (same as playground run --enable-multiple-brokers)
export ENABLE_KAFKA_NODES=true
# internal topics with 2 replicas (3 by default with 3 brokers): a topic with 3 replicas can't fit on 2 brokers, and
# Self-Balancing would refuse to remove broker 3
export PLAYGROUND_INTERNAL_TOPICS_REPLICATION_FACTOR_OVERRIDE=2
export PLAYGROUND_INTERNAL_TOPICS_MIN_ISR_OVERRIDE=1
# docker-compose.plaintext.yml only touches services that every one of these environments has (controller, broker, broker2,
# broker3, schema-registry)
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${DIR}/docker-compose.plaintext.yml"

# number of partitions of topic $1 with a replica on broker $2
function replicas_on_broker () {
    playground --output-level ERROR topic describe --topic "$1" 2>/dev/null | grep "Partition:" \
        | grep -o -E "Replicas: [0-9,]+" | awk '{print $2}' | tr ',' '\n' | grep -c -x "$2" || true
}

log "Step 1: 3 brokers, Self-Balancing enabled (trigger EMPTY_BROKER)"
playground broker describe
playground broker health --wait-healthy --max-wait 180
if [ "$PLAYGROUND_ENVIRONMENT" == "sasl-scram" ]
then
    # race of sasl-scram: start.sh creates the SCRAM user broker (the inter-broker credential) after the startup, so the
    # balancer of the controller can initialize before any broker is in the metadata. It then fails once and never retries:
    # "Bootstrap server endpoint was not provided in engine initialization context and could not be found with a listener
    # name ListenerName(SASL_PLAINTEXT) from the broker metadata", and stays STARTING. The brokers are registered now:
    # restart the controller so that the balancer initializes again
    if ! playground broker balancer status --wait-for-status ENABLED --max-wait 60
    then
        logwarn "the balancer started before the brokers were registered (sasl-scram: the SCRAM user broker is created after the startup): restarting the controller"
        playground container restart -c controller
        playground broker health --wait-healthy --max-wait 180
    fi
fi
playground broker balancer status --wait-for-status ENABLED --max-wait 900

log "Step 2: topic orders, 6 partitions with 2 replicas over the 3 brokers, 3000 records of 1 KB"
playground topic create --topic orders --nb-partitions 6 --replication-factor 2
playground topic produce --topic orders --nb-messages 3000 --record-size 1000 --forced-value '{"order": %g}'
playground topic describe --topic orders
before=$(replicas_on_broker orders 3)
log "partitions of orders with a replica on broker 3: $before"

# Self-Balancing computes a removal (or addition) plan only once it has 6 metric windows of 3 minutes: about 18 minutes
# after it started sampling, it logs "Insufficient metric windows to compute … plan … will attempt retry" every 90 seconds
# until then. The full scenario (the removal to its end, then broker 3 filled again) takes about 45 minutes:
# SBC_FULL_SCENARIO=true. By default, the script stops once the removal is accepted and waiting for the metric windows
if [ "$SBC_FULL_SCENARIO" != "true" ]
then
    log "Step 3: remove broker 3: Self-Balancing accepts the request, and waits for enough metric windows before computing the plan"
    playground broker remove --broker 3 --no-wait
    status=$(playground --output-level ERROR broker remove --broker 3 --status 2>&1)
    echo "$status"
    if ! echo "$status" | grep -q -i "removal status"
    then
        logerror "❌ no removal status for broker 3"
        exit 1
    fi
    if echo "$status" | grep -q -E "removal status - (SUCCESS|FAILED)"
    then
        logerror "❌ the removal of broker 3 should still be waiting for metric windows"
        exit 1
    fi
    log "✅ the removal of broker 3 is accepted and in progress"
    playground container logs -c controller --wait-for-log "Insufficient metric windows to compute" --max-wait 240
    log "✅ the balancer waits for enough metric windows (6 windows of 3 minutes) before computing the removal plan"
    log "🎓 the full scenario (removal to its end, then broker 3 filled again, about 45 minutes): SBC_FULL_SCENARIO=true playground run -f self-balancing-clusters<tab>"
    exit 0
fi

log "Step 3: remove broker 3: Self-Balancing moves its replicas to brokers 1 and 2, then shuts it down"
playground broker remove --broker 3 --max-wait 2400
playground topic describe --topic orders
after=$(replicas_on_broker orders 3)
if [ "$after" != "0" ]
then
    logerror "❌ broker 3 still has replicas of $after partition(s) of orders after its removal"
    exit 1
fi
log "✅ broker 3 has no replica of orders anymore (it had $before)"
playground broker describe

log "Step 4: broker 3 comes back, empty: Self-Balancing fills it (trigger EMPTY_BROKER), like a broker added to the cluster"
# the container of a removed broker exits, and restarts on its own (restart: always): start it if it did not
playground broker start --broker 3 --no-wait || true
MAX_WAIT=2400
CUR_WAIT=0
while true
do
    now=$(replicas_on_broker orders 3)
    if [ "$now" -gt 0 ]
    then
        log "✅ Self-Balancing moved replicas of $now partition(s) of orders to broker 3"
        break
    fi
    sleep 20
    CUR_WAIT=$(( CUR_WAIT+20 ))
    if [ $CUR_WAIT -ge $MAX_WAIT ]
    then
        logerror "❌ broker 3 got no replica of orders after $MAX_WAIT seconds"
        playground broker balancer status || true
        playground broker describe || true
        exit 1
    fi
done
playground topic describe --topic orders
playground broker balancer status
playground topic consume --topic orders --min-expected-messages 3000 --timeout 180 --max-messages 5

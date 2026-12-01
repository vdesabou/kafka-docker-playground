#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the connection creation rate quota of a client IP (entity type ips) is the second part of KIP-612: Apache Kafka 2.8
# ("Limit broker connection creation rate"; 2.7.0 only has "KIP-612, part 1": broker-wide and per-listener), and
# "Confluent Platform 6.2" is "based on Apache Kafka 2.8". Everything goes through --bootstrap-server: no KRaft needed
if ! version_gt $TAG_BASE "6.1.99"
then
    logwarn "the connection creation rate quota of a client IP (KIP-612, Apache Kafka 2.8) needs CP 6.2 or later"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example opens raw TCP connections to the PLAINTEXT listeners of the plaintext environment"
    exit 111
fi

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# the limits are tested on the HOST listener (broker:29092): the broker does not apply them to BROKER (broker:9092),
# its inter-broker listener (step 2 shows it)
LIMITED="broker:29092"
INTER_BROKER="broker:9092"

# run a command in the client container, without the log line that playground container exec prints
# (never fails by itself: the checks after it fail with an explicit message)
function in_client () {
    playground container exec -c client --command "$1" 2>/dev/null | grep -v "Executing command in container" || true
}

# the broker log lines that match $1 (fixed string), from the whole log: without --tail all, --no-follow only reads the
# last 200 lines (and the broker logs a lot: telemetry)
function broker_log () {
    playground container logs -c broker --no-follow --tail all 2>/dev/null | grep -F "$1" | sort -u | tail -3 || true
}

# the client container may still be starting: retry for up to 60 seconds
CLIENT_IP=""
for i in $(seq 1 12)
do
    CLIENT_IP=$(in_client "hostname -i" | grep -oE "[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+" | head -1 || true)
    [ -n "$CLIENT_IP" ] && break
    sleep 5
done
if [ -z "$CLIENT_IP" ]
then
    logerror "❌ could not get the IP address of container client after 60 seconds"
    playground container logs -c client --no-follow --tail 20 || true
    exit 1
fi
log "The clients of this example run in container client, IP $CLIENT_IP: the limits below are set on that IP only"

log "Step 1: without limit, 5 connections from client to $LIMITED stay open"
output=$(in_client "bash /tmp/scripts/open-connections.sh 5 $LIMITED 0")
echo "$output"
if ! echo "$output" | grep -q "summary open=5 closed=0"
then
    logerror "❌ the 5 connections should stay open without limit"
    exit 1
fi

log "Step 2: max.connections.per.ip.overrides=$CLIENT_IP:3 (dynamic, cluster-wide): the IP of client can have 3 connections to a broker"
playground broker config set --key max.connections.per.ip.overrides --value "$CLIENT_IP:3"
# the brokers apply a dynamic config change asynchronously
sleep 15

log "Open 5 connections to $LIMITED and keep them 40 seconds: the broker closes the 4th and the 5th"
# straight to the file (no grep in a pipe: it would buffer the lines until the end of the 40 seconds)
playground container exec -c client --command "bash /tmp/scripts/open-connections.sh 5 $LIMITED 40" > /tmp/connection-rate-limits-held.log 2>&1 &
held_pid=$!
MAX_WAIT=60
CUR_WAIT=0
until grep -q "^summary" /tmp/connection-rate-limits-held.log 2>/dev/null
do
    sleep 2
    CUR_WAIT=$((CUR_WAIT + 2))
    if [ $CUR_WAIT -ge $MAX_WAIT ]
    then
        logerror "❌ open-connections.sh did not finish in $MAX_WAIT seconds"
        cat /tmp/connection-rate-limits-held.log
        exit 1
    fi
done
grep -E "^connection|^summary" /tmp/connection-rate-limits-held.log
if ! grep -q "summary open=3 closed=2" /tmp/connection-rate-limits-held.log
then
    logerror "❌ with max.connections.per.ip.overrides=$CLIENT_IP:3, 3 connections should stay open and 2 be closed"
    exit 1
fi
log "✅ 3 connections open, the next 2 closed by the broker"

log "The broker log: the rejected connections"
rejected=$(broker_log "Rejected connection from /$CLIENT_IP")
echo "$rejected"
if [ -z "$rejected" ]
then
    logerror "❌ no 'Rejected connection from /$CLIENT_IP' line in the broker log"
    exit 1
fi
log "✅ the broker logged the rejected connections"

log "While the 3 connections are open, a Kafka client of the same IP cannot connect to $LIMITED"
client_output=$(in_client "bash /tmp/scripts/kafka-client.sh 20 $LIMITED")
echo "$client_output"
if echo "$client_output" | grep -q "client exit code 0"
then
    logerror "❌ the Kafka client should fail while its IP already has 3 connections"
    exit 1
fi
log "✅ the Kafka client of $CLIENT_IP failed on $LIMITED"

log "... but the same client works on $INTER_BROKER, the inter-broker listener: the per-IP limit does not apply to it"
client_output=$(in_client "bash /tmp/scripts/kafka-client.sh 30 $INTER_BROKER")
echo "$client_output" | tail -2
if ! echo "$client_output" | grep -q "client exit code 0"
then
    logerror "❌ the Kafka client should work on the inter-broker listener $INTER_BROKER"
    exit 1
fi
log "✅ the Kafka client of $CLIENT_IP works on the inter-broker listener"
wait $held_pid 2>/dev/null || true

log "Step 3: remove the override: 5 connections stay open again"
playground broker config delete --key max.connections.per.ip.overrides
sleep 15
output=$(in_client "bash /tmp/scripts/open-connections.sh 5 $LIMITED 0")
echo "$output" | tail -1
if ! echo "$output" | grep -q "summary open=5 closed=0"
then
    logerror "❌ the 5 connections should stay open once the override is removed"
    exit 1
fi
log "✅ no limit on $CLIENT_IP anymore"

log "Step 4: a connection creation rate quota of 1 connection per second on the IP of client (KIP-612)"
playground quota set --ip "$CLIENT_IP" --connection-creation-rate 1
playground quota get --ip "$CLIENT_IP"
sleep 15

log "A burst of 30 connections opened at once from client: the rate is measured over the quota window (11 samples of 1 second by default), so 10 at once stay under 1 per second, 30 do not: the broker delays the new connections above the rate, then closes them"
burst=$(in_client "bash /tmp/scripts/open-connections.sh 30 $LIMITED 0 burst")
echo "$burst"
closed=$(echo "$burst" | sed -n 's/^summary open=[0-9]* closed=\([0-9]*\).*/\1/p')
if [ -z "$closed" ] || [ "$closed" -lt 3 ]
then
    logerror "❌ with connection_creation_rate=1, most connections of the burst should be closed (closed=${closed:-?})"
    exit 1
fi
log "✅ $closed connections of the burst were throttled and closed by the broker"

log "The throttle time of the connections of an IP, in the broker metrics (ip-connection-accept-throttle-time)"
playground get-jmx-metrics -c broker --mbean "kafka.network:type=socket-server-metrics,*" 2>/dev/null | grep -iE "ip-connection-accept-throttle-time|connection-accept-throttle-time" | head -6 || true

log "Step 5: remove the quota: the same burst is not throttled anymore"
playground quota delete --ip "$CLIENT_IP"
sleep 15
burst=$(in_client "bash /tmp/scripts/open-connections.sh 30 $LIMITED 0 burst")
echo "$burst" | tail -1
if ! echo "$burst" | grep -q "summary open=30 closed=0"
then
    logerror "❌ without quota, the 30 connections of the burst should stay open"
    exit 1
fi
log "✅ without quota, the 30 connections of the burst were accepted"

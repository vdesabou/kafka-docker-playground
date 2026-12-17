#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# KIP-1017 (Apache Kafka 3.9+): GET /health on a Connect worker, served by the herder tick thread, so it says
# whether the worker can actually work (healthy / starting / unhealthy), which GET /connectors does not
if ! version_gt $TAG_BASE "7.8.99"
then
    logwarn "the health endpoint of a Connect worker needs CP 7.9 (Apache Kafka 3.9) or later"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# One GET /health per step, kept in $health_json: the endpoint can take 10 seconds or more to answer when the
# herder thread is blocked, so the example asks once and reads the status, the message and the exit code from there
health_json=""
health_exit_code=0
function get_health () {
    set +e
    health_json=$(playground connector worker-health --json 2>/dev/null)
    health_exit_code=$?
    set -e
    log "📋 GET /health: $(echo "$health_json" | jq -r '.[0] | "\(.http_code) \(.status // "no answer") - \(.message // "")"')"
}

# fails the example when the worker is not in the expected state
function expect_health () {
    expected_status="$1"
    expected_exit_code="$2"
    status=$(echo "$health_json" | jq -r '.[0].status // empty')
    if [[ "$status" != "$expected_status" ]] || [[ "$health_exit_code" != "$expected_exit_code" ]]
    then
        logerror "❌ expected the worker to be $expected_status (exit $expected_exit_code), got ${status:-no answer} and exit $health_exit_code"
        exit 1
    fi
}

log "1️⃣ the worker is up: GET /health answers 200 healthy"
playground connector worker-health
get_health
expect_health healthy 0

log "Writing 100 lines in /tmp/lines.txt of the connect container"
playground container exec --container connect --command "seq -f 'line %g' 1 100 > /tmp/lines.txt"

playground connector create-or-update --connector filestream-health << EOF
{
  "connector.class": "org.apache.kafka.connect.file.FileStreamSourceConnector",
  "file": "/tmp/lines.txt",
  "topic": "lines",
  "tasks.max": "1",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter": "org.apache.kafka.connect.storage.StringConverter"
}
EOF

log "2️⃣ the worker can no longer reach the brokers: its herder thread blocks, GET /health answers 500 unhealthy"
# the rules are set on the broker container, so they survive the restart of the worker in step 3
playground debug block-traffic --container broker --destination connect --both-ways --action start
log "⏳ waiting 60 seconds for the herder thread to block on Kafka"
sleep 60
get_health
expect_health unhealthy 1
log "📋 the message above names the operation the thread is stuck in, and since when"

log "⚠️ meanwhile the other endpoints still answer, from what the worker has in memory: a liveness probe on"
log "⚠️ GET / or GET /connectors sees nothing wrong, which is why the health endpoint exists"
set +e
timeout 90 playground connector status --connector filestream-health
set -e

log "3️⃣ a worker that restarts on a very slow link: 503 starting until it has read its internal topics"
# the brokers must be reachable, only slow: with the traffic blocked the worker never even opens its REST port
# (it needs the brokers before the REST server binds), and there is no 503 to see. 1500 ms on the answers of the
# broker makes the startup take about 90 seconds. The rule is on the broker, so the restart of the worker keeps it
# (as long as the worker keeps its IP, see below)
playground debug block-traffic --container broker --destination connect --both-ways --action stop
playground debug degrade-traffic --container broker --destination connect --latency 1500ms --action start
# --no-wait: this worker needs more than a minute to finish its startup, and 'container start' (like
# 'container restart') waits for GET /health to answer 200
playground container stop --container connect --timeout 30
playground container start --container connect --no-wait
# again, now that the worker runs: podman gives a restarted container a new IP (the next free one, not the previous
# one), so the rule set above still targets the old address there. --action start replaces the previous rule. The
# worker reads its internal topics only once its REST port is bound, about 15 seconds after the start
playground debug degrade-traffic --container broker --destination connect --latency 1500ms --action start

log "⏳ waiting for GET /health to answer 503 starting (up to 180 seconds)"
start_wait=$SECONDS
seen_starting=0
while [[ $(( SECONDS - start_wait )) -lt 180 ]]
do
    get_health
    status=$(echo "$health_json" | jq -r '.[0].status // empty')
    # 💀 no answer: the REST server is not bound yet. 🤷 404: it is bound, the resources are not registered yet
    if [[ "$status" == "starting" ]]
    then
        seen_starting=1
        break
    fi
    if [[ "$status" == "healthy" ]]
    then
        break
    fi
    sleep 2
done
if [[ $seen_starting -eq 0 ]]
then
    logerror "❌ GET /health never answered 503 starting in the $(( SECONDS - start_wait )) seconds the worker took to start"
    exit 1
fi
expect_health starting 1
log "📋 startup is not finished, so the connector endpoints fail:"
set +e
timeout 90 playground connector status --connector filestream-health
set -e

log "4️⃣ the network is normal again: the worker finishes its startup and the connector runs again"
playground debug degrade-traffic --container broker --destination connect --action stop
playground connector worker-health --wait-healthy --max-wait 300
get_health
expect_health healthy 0
playground connector status --connector filestream-health
playground topic consume --topic lines --min-expected-messages 100 --timeout 120

log "🎓 as a Kubernetes liveness probe: GET /health on the REST port, with failureThreshold 3 or more (the endpoint"
log "🎓 waits up to 10 seconds) and a readiness probe that keeps a starting worker out of the service: see the README"
log "🎓 playground container wait-for-connect-rest-api-ready and playground container start wait on this endpoint too"

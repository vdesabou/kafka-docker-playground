#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# 3 workers in the same Connect cluster: connect, connect2, connect3
export ENABLE_CONNECT_NODES=true

CONNECTOR=datagen-rebalancing
NB_TASKS=6
WORKERS="connect connect2 connect3"
# CONNECT_SCHEDULED_REBALANCE_MAX_DELAY_MS of docker-compose.plaintext.yml
SCHEDULED_REBALANCE_MAX_DELAY_SECONDS=120
# CONNECT_INTER_WORKER_KEY_TTL_MS of docker-compose.plaintext.yml (default 3600000, 1 hour)
INTER_WORKER_KEY_TTL_SECONDS=60
CONFIG_TOPIC=connect-configs

# The tasks a worker really runs: the connector-running-task-count JMX metric of that worker (0 when it is down).
# The status of the connector (REST API, status topic) is not enough: it keeps the last state each worker wrote, so
# the tasks of a crashed worker stay "RUNNING" on it until another worker starts them
function tasks_run_by () {
  # a stopped or killed worker has no JMX metrics: 0
  count=$(playground get-jmx-metrics --container "$1" --domain kafka.connect 2>/dev/null | awk -v c="$CONNECTOR" '/^#mbean/ {inblk = ($0 ~ "connector=" c ",type=connect-worker-metrics")} inblk && /connector-running-task-count/ {gsub(/[^0-9]/, "", $0); print; exit}')
  echo "${count:-0}"
}

# "connect=2 connect2=2 connect3=2"
function task_distribution () {
  distribution=""
  for worker in $WORKERS
  do
    distribution="$distribution $worker=$(tasks_run_by "$worker")"
  done
  echo "${distribution# }"
}

# number of tasks running on the workers other than $1
function tasks_run_by_others () {
  total=0
  for worker in $WORKERS
  do
    if [[ "$worker" != "$1" ]]
    then
      total=$(( total + $(tasks_run_by "$worker") ))
    fi
  done
  echo "$total"
}

# wait until the 6 tasks run on the 3 workers, 2 each
function wait_for_balanced_tasks () {
  max_wait=$1
  start_wait=$SECONDS
  while true
  do
    distribution=$(task_distribution)
    if [[ "$distribution" == "connect=2 connect2=2 connect3=2" ]]
    then
      log "✅ tasks balanced after $(( SECONDS - start_wait )) seconds: $distribution"
      return 0
    fi
    if [[ $(( SECONDS - start_wait )) -gt $max_wait ]]
    then
      logerror "❌ tasks are not balanced after $max_wait seconds: $distribution"
      playground connector status --connector "$CONNECTOR"
      exit 1
    fi
    sleep 3
  done
}

# wait until the other workers run the 6 tasks without $1, print the seconds it took since $2
function wait_for_tasks_moved_off () {
  worker=$1
  since=$2
  max_wait=$3
  while [[ "$(tasks_run_by_others "$worker")" != "$NB_TASKS" ]]
  do
    if [[ $(( SECONDS - since )) -gt $max_wait ]]
    then
      logerror "❌ the tasks of $worker did not move within $max_wait seconds: $(task_distribution)"
      exit 1
    fi
    sleep 2
  done
  echo $(( SECONDS - since ))
}

# the session key records of the config topic (KIP-507): the leader writes one at startup, then every
# inter.worker.key.ttl.ms. grep returns 1 when there is none, and the example runs with set -e
function session_key_records () {
  playground topic consume --topic "$CONFIG_TOPIC" 2>/dev/null | grep "Key:session-key" || true
}

function leader_name () {
  playground connector display-leader-name 2>/dev/null | tail -1
}

# the playground CLI talks to the REST API of connect (localhost:8083): keep it up, and make another worker the leader
# by restarting connect (a clean shutdown: the group elects a new leader at once)
function move_leadership_off_connect () {
  leader=$(leader_name)
  log "👑 the leader is $leader"
  if [[ "$leader" == "connect" ]]
  then
    log "🔁 restarting connect so that the leadership moves to connect2 or connect3"
    playground container restart --container connect
    wait_for_balanced_tasks 120
    leader=$(leader_name)
    log "👑 the leader is now $leader"
  fi
  if [[ "$leader" != "connect2" ]] && [[ "$leader" != "connect3" ]]
  then
    logerror "❌ could not get connect2 or connect3 as the leader (leader: '$leader')"
    exit 1
  fi
}

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

log "Creating $CONNECTOR connector with $NB_TASKS tasks"
playground connector create-or-update --connector "$CONNECTOR" << EOF
{
  "connector.class": "io.confluent.kafka.connect.datagen.DatagenConnector",
  "tasks.max": "$NB_TASKS",
  "kafka.topic": "users",
  "quickstart": "users",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter": "org.apache.kafka.connect.json.JsonConverter",
  "value.converter.schemas.enable": "false",
  "max.interval": 1000,
  "iterations": -1
}
EOF

log "1️⃣ The leader spreads the $NB_TASKS tasks over the 3 workers"
wait_for_balanced_tasks 120
playground connector status --connector "$CONNECTOR"

log "🔐 KIP-507: the workers use the sessioned protocol (version 2): internal requests between workers are signed"
playground container logs --container connect --no-follow --grep "with protocol version" | tail -1

# The internal endpoint that a follower calls to give the task configs to the leader: there is no playground command
# for it on purpose, it is not meant to be called by hand. Without a signature, or with a wrong one, it is refused
log "🔐 an unsigned internal request (POST /connectors/$CONNECTOR/tasks) is refused"
unsigned=$(curl -s -X POST -H "Content-Type: application/json" --data '[]' "http://localhost:8083/connectors/$CONNECTOR/tasks")
echo "$unsigned"
if ! echo "$unsigned" | grep -qi "signature"
then
  logerror "❌ the unsigned internal request was not refused for a missing signature"
  exit 1
fi
log "🔐 an internal request signed with another key is refused"
forged=$(curl -s -X POST -H "Content-Type: application/json" -H "X-Connect-Authorization: bm90LXRoZS1zZXNzaW9uLWtleQ==" -H "X-Connect-Request-Signature-Algorithm: HmacSHA256" --data '[]' "http://localhost:8083/connectors/$CONNECTOR/tasks")
echo "$forged"
if ! echo "$forged" | grep -qi "signature"
then
  logerror "❌ the forged internal request was not refused for its signature"
  exit 1
fi
# the customer version of the same refusal: one worker configured with inter.worker.signature.algorithm (or
# inter.worker.verification.algorithms) that the others do not accept, for example after a FIPS change
log "🔐 an internal request signed with an algorithm this worker does not accept is refused, and the message names the configuration to fix"
unsupported=$(curl -s -X POST -H "Content-Type: application/json" -H "X-Connect-Authorization: bm90LXRoZS1zZXNzaW9uLWtleQ==" -H "X-Connect-Request-Signature-Algorithm: HmacSHA1" --data '[]' "http://localhost:8083/connectors/$CONNECTOR/tasks")
echo "$unsupported"
if ! echo "$unsupported" | grep -q "does not support"
then
  logerror "❌ the request signed with HmacSHA1 was not refused by a worker that only accepts [HmacSHA256]"
  exit 1
fi

log "🔑 the key the workers sign with is a record of the config topic, written by the leader:"
session_key_records | tail -1
first_session_key=$(session_key_records | tail -1 | sed 's/.*"key":"\([^"]*\)".*/\1/')
if [[ -z "$first_session_key" ]]
then
  logerror "❌ no session-key record in the config topic although connect.protocol is sessioned"
  exit 1
fi
log "⚠️ anybody who can read the config topic can sign internal requests: it needs its ACLs, like the offsets and status topics"

log "2️⃣ Leader election"
move_leadership_off_connect

log "3️⃣ Clean shutdown of the leader $leader (SIGTERM): it stops its tasks and leaves the group, the new leader has no view of the previous assignments, they move at once"
playground container stop --container "$leader" --timeout 30
elapsed=$(wait_for_tasks_moved_off "$leader" $SECONDS 45)
log "✅ the $NB_TASKS tasks run on the 2 other workers $elapsed seconds after the clean shutdown: $(task_distribution)"
new_leader=$(leader_name)
log "👑 new leader: $new_leader"
if [[ "$new_leader" == "$leader" ]]
then
  logerror "❌ the leader did not change after the shutdown of $leader"
  exit 1
fi

log "▶️ starting $leader again: it joins as a follower, and the next rebalances give it 2 tasks back (revocation first, then assignment)"
playground container start --container "$leader"
wait_for_balanced_tasks 120

# the crash scenarios: a follower first (connect2 or connect3, not the leader), then the leader
leader=$(leader_name)
log "👑 the leader is $leader"
if [[ "$leader" == "connect2" ]]
then
  follower=connect3
else
  follower=connect2
fi

log "4️⃣ Crash of the follower $follower (SIGKILL), back 25 seconds later, within scheduled.rebalance.max.delay.ms (${SCHEDULED_REBALANCE_MAX_DELAY_SECONDS}s)"
playground container kill --container "$follower"
crash_time=$SECONDS
sleep 20
log "📋 20 seconds after the crash, the status of the connector still shows the tasks of $follower RUNNING on $follower (💀: playground connector status sees that the container is down):"
playground connector status --connector "$CONNECTOR"
nb_worker_down=$(playground connector status --connector "$CONNECTOR" --json 2>/dev/null | jq '[.[0].tasks[] | select(.worker_down == true)] | length')
if [[ "$nb_worker_down" != "2" ]]
then
  logerror "❌ playground connector status --json: expected 2 tasks with worker_down, got $nb_worker_down"
  exit 1
fi
distribution=$(task_distribution)
log "📋 what the workers really run (JMX connector-running-task-count): $distribution"
others=$(tasks_run_by_others "$follower")
if [[ "$others" != "4" ]]
then
  logerror "❌ expected the 2 tasks of $follower to run nowhere during the delay, the other workers run $others tasks"
  exit 1
fi
log "✅ the 2 tasks of $follower run nowhere: the leader keeps them for $follower until the delay expires"
playground container start --container "$follower"
log "📋 $follower is back in the group, it gets its tasks back only when the delay expires: $(task_distribution)"
log "📋 the status still says RUNNING on $follower, playground connector status compares with what $follower really runs (JMX):"
playground connector status --connector "$CONNECTOR"
stale=$(playground connector status --connector "$CONNECTOR" --json 2>/dev/null | jq -r --arg w "$follower" '"\(.[0].stale_running_tasks // false) \(.[0].running_tasks_per_worker[$w] // "?")"')
# the delay starts when the group notices the crash (about 10 seconds): on a slow machine, the worker can need so long to
# start that the delay has expired already, and it runs its tasks again
if [[ $(( SECONDS - crash_time )) -lt $(( SCHEDULED_REBALANCE_MAX_DELAY_SECONDS + 5 )) ]] && [[ "$stale" != "true 0" ]]
then
  logerror "❌ playground connector status --json: expected stale_running_tasks true and 0 task really running on $follower, got '$stale'"
  exit 1
fi
wait_for_balanced_tasks $(( SCHEDULED_REBALANCE_MAX_DELAY_SECONDS + 60 ))
elapsed=$(( SECONDS - crash_time ))
log "✅ $follower runs its 2 tasks again $elapsed seconds after the crash, the other workers never got them"
if [[ $elapsed -lt $(( SCHEDULED_REBALANCE_MAX_DELAY_SECONDS - 15 )) ]]
then
  logerror "❌ $follower got its tasks back after $elapsed seconds, before scheduled.rebalance.max.delay.ms (${SCHEDULED_REBALANCE_MAX_DELAY_SECONDS}s)"
  exit 1
fi
log "📋 the leader $leader postponed the reassignment when $follower came back, then gave the tasks to it:"
playground container logs --container "$leader" --no-follow --grep "Delayed rebalance in progress\|Delayed rebalance expired" | awk '!seen[$0]++' | tail -2

log "5️⃣ Clean shutdown of the follower $follower (SIGTERM, a rolling restart), no restart: unlike the leader in 3️⃣, its tasks wait for scheduled.rebalance.max.delay.ms too, then move"
playground container stop --container "$follower" --timeout 30
elapsed=$(wait_for_tasks_moved_off "$follower" $SECONDS $(( SCHEDULED_REBALANCE_MAX_DELAY_SECONDS + 90 )))
log "✅ the $NB_TASKS tasks run on the 2 other workers $elapsed seconds after the clean shutdown: $(task_distribution)"
if [[ $elapsed -lt $(( SCHEDULED_REBALANCE_MAX_DELAY_SECONDS - 15 )) ]]
then
  logerror "❌ the tasks moved after $elapsed seconds, before scheduled.rebalance.max.delay.ms (${SCHEDULED_REBALANCE_MAX_DELAY_SECONDS}s)"
  exit 1
fi
log "📋 the leader $leader, when the delay expired with no worker back:"
playground container logs --container "$leader" --no-follow --grep "No single candidate worker was found" | awk '!seen[$0]++' | tail -1

log "▶️ starting $follower again"
playground container start --container "$follower"
wait_for_balanced_tasks 120

log "6️⃣ Crash of the leader (SIGKILL): no delay this time, its tasks move as soon as the group notices the departure"
move_leadership_off_connect
playground container kill --container "$leader"
elapsed=$(wait_for_tasks_moved_off "$leader" $SECONDS $(( SCHEDULED_REBALANCE_MAX_DELAY_SECONDS + 90 )))
new_leader=$(leader_name)
log "✅ the $NB_TASKS tasks run on the 2 other workers $elapsed seconds after the crash of the leader: $(task_distribution), new leader: $new_leader"
if [[ $elapsed -ge $(( SCHEDULED_REBALANCE_MAX_DELAY_SECONDS - 15 )) ]]
then
  logerror "❌ the tasks of the crashed leader waited $elapsed seconds: expected no scheduled rebalance delay"
  exit 1
fi
log "📋 the new leader $new_leader has no view of the previous assignments: the tasks of the dead leader are not 'lost' (no delay) but new"
playground container logs --container "$new_leader" --no-follow --grep "Clearing the view of previous assignments" | awk '!seen[$0]++' | tail -1

log "▶️ starting $leader again"
playground container start --container "$leader"
wait_for_balanced_tasks 120

log "7️⃣ KIP-507: the leader has rotated the session key every ${INTER_WORKER_KEY_TTL_SECONDS} seconds (inter.worker.key.ttl.ms) since the start of the example"
nb_session_keys=$(session_key_records | wc -l | tr -d ' ')
last_session_key=$(session_key_records | tail -1 | sed 's/.*"key":"\([^"]*\)".*/\1/')
session_key_records | tail -1
log "📋 $nb_session_keys session keys written in $CONFIG_TOPIC since the workers started"
if [[ "$last_session_key" == "$first_session_key" ]]
then
  logerror "❌ the session key never changed although inter.worker.key.ttl.ms is ${INTER_WORKER_KEY_TTL_SECONDS} seconds and the example ran for $(( SECONDS / 60 )) minutes"
  exit 1
fi
log "✅ the key changed: a worker that keeps an old key (a long GC pause, a clock far off) sees its internal requests refused until it reads the new one from the config topic"

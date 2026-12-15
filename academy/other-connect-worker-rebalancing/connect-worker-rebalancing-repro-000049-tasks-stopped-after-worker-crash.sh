#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# 3 workers in the same Connect cluster: connect, connect2, connect3
export ENABLE_CONNECT_NODES=true

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.repro-000049-tasks-stopped-after-worker-crash.yml"

# the customer's connector: a source with 6 tasks, each one reads a sixth of the sensors
log "Creating sensors-source connector with 6 tasks"
playground connector create-or-update --connector sensors-source << EOF
{
  "connector.class": "io.confluent.kafka.connect.datagen.DatagenConnector",
  "tasks.max": "6",
  "kafka.topic": "sensors",
  "quickstart": "users",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter": "org.apache.kafka.connect.json.JsonConverter",
  "value.converter.schemas.enable": "false",
  "max.interval": 1000,
  "iterations": -1
}
EOF

# number of tasks of sensors-source RUNNING on worker $1, from the status
function status_tasks_on () {
  playground connector status --connector sensors-source --json 2>/dev/null | jq -r --arg w "$1" '[.[0].tasks[] | select(.state == "RUNNING" and (((.worker_id // "") | split(":")[0]) == $w))] | length'
}

function wait_for_2_tasks_per_worker () {
  start_wait=$SECONDS
  while [[ "$(status_tasks_on connect) $(status_tasks_on connect2) $(status_tasks_on connect3)" != "2 2 2" ]]
  do
    if [[ $(( SECONDS - start_wait )) -gt 120 ]]
    then
      logerror "❌ the 6 tasks are not spread over the 3 workers after 120 seconds"
      playground connector status --connector sensors-source
      exit 1
    fi
    sleep 3
  done
}
wait_for_2_tasks_per_worker

# in the customer's cluster, the crashed worker was not the leader: if connect2 is the leader, restart it cleanly, the
# group elects another one
for attempt in 1 2 3
do
  leader=$(playground connector display-leader-name 2>/dev/null | tail -1)
  if [[ -n "$leader" ]] && [[ "$leader" != "connect2" ]]
  then
    break
  fi
  playground container restart --container connect2
  wait_for_2_tasks_per_worker
done
if [[ -z "$leader" ]] || [[ "$leader" == "connect2" ]]
then
  logerror "❌ connect2 is still the leader"
  exit 1
fi

log "Every worker runs 2 tasks"
playground connector status --connector sensors-source

# the issue: connect2 is OOM-killed, Kubernetes starts it again
log "💥 connect2 is OOM-killed"
playground container kill --container connect2
sleep 20
log "20 seconds later:"
playground connector status --connector sensors-source

log "♻️ connect2 is started again"
playground container start --container connect2
log "connect2 is back:"
playground connector status --connector sensors-source

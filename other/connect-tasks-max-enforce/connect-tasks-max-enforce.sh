#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# KIP-1004 (Apache Kafka 3.8+): the worker refuses a connector that generates more tasks than tasks.max, unless the
# connector sets tasks.max.enforce=false (deprecated, to be removed in a future release)
if ! version_gt $TAG_BASE "7.7.99"
then
    logwarn "tasks.max.enforce needs CP 7.8 (Apache Kafka 3.8) or later"
    exit 111
fi

for component in TooManyTasksConnector
do
    set +e
    log "🏗 Building jar for ${component}"
    build_java_component_with_retry "${component}" docker run -i --rm -e KAFKA_CLIENT_TAG=$KAFKA_CLIENT_TAG -e TAG=$TAG_BASE -v "${PWD}/${component}":/usr/src/mymaven -v "$HOME/.m2":/root/.m2 -v "$PWD/../../scripts/settings.xml:/tmp/settings.xml" -v "${PWD}/${component}/target:/usr/src/mymaven/target" -w /usr/src/mymaven maven:3.9.11-eclipse-temurin-17 mvn -s /tmp/settings.xml -Dkafka.client.tag=$KAFKA_CLIENT_TAG package
    set -e
done

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# number of tasks of the connector, from its status
function nb_tasks () {
    playground connector status --connector too-many-tasks --json 2>/dev/null | jq '.[0].tasks | length'
}

log "1️⃣ tasks.max=2, but the connector returns 4 task configs (tasks.max.enforce=true, the default)"
set +e
playground connector create-or-update --connector too-many-tasks > /tmp/too-many-tasks-create.log 2>&1 << EOF
{
  "connector.class": "com.github.vdesabou.kafka.connect.TooManyTasksSourceConnector",
  "tasks.max": "2",
  "extra.tasks": "2",
  "topic": "too-many-tasks",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter": "org.apache.kafka.connect.storage.StringConverter"
}
EOF
set -e
sleep 5
playground connector status --connector too-many-tasks || true
state=$(playground connector status --connector too-many-tasks --json 2>/dev/null | jq -r '.[0].state')
trace=$(playground connector status --connector too-many-tasks --json 2>/dev/null | jq -r '.[0].trace // empty')
if [[ "$state" != "FAILED" ]] || [[ "$trace" != *TooManyTasksException* ]]
then
    logerror "❌ expected the connector FAILED with TooManyTasksException, got $state"
    exit 1
fi
log "📋 the error of the connector:"
echo "$trace" | grep -o "TooManyTasksException: .*" | head -1
log "📋 nb of tasks: $(nb_tasks) (the worker created none)"

log "2️⃣ the escape hatch: tasks.max.enforce=false, the 4 tasks run"
playground connector create-or-update --connector too-many-tasks << EOF
{
  "connector.class": "com.github.vdesabou.kafka.connect.TooManyTasksSourceConnector",
  "tasks.max": "2",
  "tasks.max.enforce": "false",
  "extra.tasks": "2",
  "topic": "too-many-tasks",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter": "org.apache.kafka.connect.storage.StringConverter"
}
EOF
playground connector restart --connector too-many-tasks
sleep 10
playground connector status --connector too-many-tasks
if [[ "$(nb_tasks)" != "4" ]]
then
    logerror "❌ expected 4 tasks with tasks.max.enforce=false, got $(nb_tasks)"
    exit 1
fi
log "📋 the warning of the worker:"
playground container logs --container connect --no-follow --grep "has generated" | grep "WARN" | grep "|worker]" | tail -1 | cut -c1-300
playground topic consume --topic too-many-tasks --min-expected-messages 8 --timeout 60 | grep -o "task [0-9] record [0-9]*" | sort -u | head -8

log "3️⃣ back to tasks.max.enforce=true while the 4 tasks run"
playground connector create-or-update --connector too-many-tasks --no-wait << EOF
{
  "connector.class": "com.github.vdesabou.kafka.connect.TooManyTasksSourceConnector",
  "tasks.max": "2",
  "tasks.max.enforce": "true",
  "extra.tasks": "2",
  "topic": "too-many-tasks",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter": "org.apache.kafka.connect.storage.StringConverter"
}
EOF
sleep 15
playground connector status --connector too-many-tasks || true
state=$(playground connector status --connector too-many-tasks --json 2>/dev/null | jq -r '.[0].state')
running=$(playground connector status --connector too-many-tasks --json 2>/dev/null | jq '[.[0].tasks[] | select(.state == "RUNNING")] | length')
log "📋 the connector is $state, but its $running existing tasks keep running: the check is done when the connector generates its task configs"
if [[ "$state" != "FAILED" ]] || [[ "$running" != "4" ]]
then
    logerror "❌ expected the connector FAILED with its 4 tasks still RUNNING, got $state and $running tasks RUNNING"
    exit 1
fi

log "4️⃣ the fix: a connector that respects tasks.max (here extra.tasks=0)"
playground connector create-or-update --connector too-many-tasks << EOF
{
  "connector.class": "com.github.vdesabou.kafka.connect.TooManyTasksSourceConnector",
  "tasks.max": "2",
  "extra.tasks": "0",
  "topic": "too-many-tasks",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter": "org.apache.kafka.connect.storage.StringConverter"
}
EOF
playground connector restart --connector too-many-tasks
sleep 10
playground connector status --connector too-many-tasks
if [[ "$(nb_tasks)" != "2" ]]
then
    logerror "❌ expected 2 tasks once the connector respects tasks.max, got $(nb_tasks)"
    exit 1
fi

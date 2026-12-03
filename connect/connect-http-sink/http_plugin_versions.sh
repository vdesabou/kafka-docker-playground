#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# Several versions of one connector plugin on the same worker (KIP-891, Apache Kafka 4.1): each connector picks its
# version with connector.plugin.version, and can move to another one with a config update
if ! version_gt $TAG_BASE "8.0.99"
then
     logwarn "Several versions of a connector plugin on one worker (KIP-891) need CP 8.1 or later (Apache Kafka 4.1)"
     exit 111
fi

# the older version, installed next to the one of the example (latest, or --connector-tag)
OLDER_VERSION="1.7.12"
if [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG $OLDER_VERSION
then
     logwarn "this example installs $OLDER_VERSION next to the version of the example: use a --connector-tag higher than $OLDER_VERSION"
     exit 111
fi

# utils.sh installed the HTTP sink of the example in confluent-hub/confluentinc-kafka-connect-http, the
# CONNECT_PLUGIN_PATH entry of docker-compose.plaintext.yml. Each subfolder of a plugin path entry is a separate plugin
# location with its own class loader: the older version goes in a subfolder, next to lib/
plugin_folder="${DIR}/../../confluent-hub/confluentinc-kafka-connect-http"
if [ ! -f "$plugin_folder/manifest.json" ]
then
     logerror "❌ $plugin_folder/manifest.json does not exist"
     exit 1
fi
LATEST_VERSION=$(jq -r '.version' "$plugin_folder/manifest.json")

log "🎱 Installing confluentinc/kafka-connect-http:$OLDER_VERSION in a second plugin location ($plugin_folder/older-$OLDER_VERSION)"
install_command="docker run -u0 -i --rm -v ${plugin_folder}:/plugin ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} bash -c \"mkdir -p /plugin/older-$OLDER_VERSION && confluent-hub install --no-prompt --component-dir /plugin/older-$OLDER_VERSION confluentinc/kafka-connect-http:$OLDER_VERSION && chown -R $(id -u $USER):$(id -g $USER) /plugin/older-$OLDER_VERSION\""
if ! install_connector_with_retry "$install_command"
then
     logerror "❌ failed to install confluentinc/kafka-connect-http:$OLDER_VERSION"
     tail -100 /tmp/result.log
     exit 1
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

log "🎨 Both versions of HttpSinkConnector are installed on the worker ($OLDER_VERSION and $LATEST_VERSION)"
playground connector plugins | tee /tmp/http-plugin-versions-plugins.txt
nb_versions=$(grep -c "io.confluent.connect.http.HttpSinkConnector " /tmp/http-plugin-versions-plugins.txt || true)
if [ "$nb_versions" != "2" ]
then
     logerror "❌ expected 2 versions of HttpSinkConnector, got $nb_versions"
     exit 1
fi

log "Sending messages to topic http-messages"
playground topic produce -t http-messages --nb-messages 10 << 'EOF'
{
    "id": "iteration.index",
    "name": "faker.internet.userName()",
    "email": "faker.internet.exampleEmail()"
}
EOF

log "Set webserver to reply with 200"
playground tools http-server set-response --status-code 200

# http sink config, with $2 as an extra line (connector.plugin.version)
function http_sink_config () {
     name="$1"
     version_line="$2"
     cat << EOF
{
     "topics": "http-messages",
     "tasks.max": "1",
     "connector.class": "io.confluent.connect.http.HttpSinkConnector",
     $version_line
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter":"org.apache.kafka.connect.json.JsonConverter",
     "value.converter.schemas.enable":"false",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1",
     "reporter.bootstrap.servers": "broker:9092",
     "reporter.error.topic.name": "error-responses",
     "reporter.error.topic.replication.factor": 1,
     "reporter.result.topic.name": "success-responses-$name",
     "reporter.result.topic.replication.factor": 1,
     "reporter.result.topic.value.format": "string",
     "http.api.url": "http://httpserver:9006",
     "request.body.format" : "json",
     "headers": "Content-Type: application/json"
}
EOF
}

# plugin version of connector $1 and of its tasks, from its status (KIP-891)
function check_running_version () {
     name="$1"
     expected="$2"
     for i in $(seq 1 30)
     do
          versions=$(playground connector status --connector "$name" --json 2>/dev/null | jq -r '.[0] | [.version, .tasks[].version] | unique | join(",")')
          if [ "$versions" == "$expected" ]
          then
               log "✅ $name: connector and tasks run version $expected"
               return 0
          fi
          sleep 2
     done
     logerror "❌ $name: expected version $expected, got $versions"
     exit 1
}

log "🔌 http-sink-default: no connector.plugin.version, the worker picks the latest version installed"
http_sink_config http-sink-default "" | playground connector create-or-update --connector http-sink-default
check_running_version http-sink-default "$LATEST_VERSION"

log "📌 http-sink-pinned: connector.plugin.version=$OLDER_VERSION"
http_sink_config http-sink-pinned "\"connector.plugin.version\": \"$OLDER_VERSION\"," | playground connector create-or-update --connector http-sink-pinned
check_running_version http-sink-pinned "$OLDER_VERSION"

log "Both connectors send the 10 records"
playground topic consume --topic success-responses-http-sink-default --min-expected-messages 10 --timeout 60
playground topic consume --topic success-responses-http-sink-pinned --min-expected-messages 10 --timeout 60

log "🧪 A version that is not installed is refused before anything is created"
set +e
http_sink_config http-sink-missing "\"connector.plugin.version\": \"1.7.11\"," | playground connector validate > /tmp/http-plugin-versions-validate.log 2>&1
validate_exit=$?
set -e
cat /tmp/http-plugin-versions-validate.log
if [ $validate_exit -eq 0 ] || ! grep -q "available versions" /tmp/http-plugin-versions-validate.log
then
     logerror "❌ connector.plugin.version=1.7.11 should be refused (not installed)"
     exit 1
fi

log "📐 A version range (Maven syntax): [1.7.0,1.7.13) picks the highest installed version in it"
http_sink_config http-sink-pinned "\"connector.plugin.version\": \"[1.7.0,1.7.13)\"," | playground connector create-or-update --connector http-sink-pinned
check_running_version http-sink-pinned "$OLDER_VERSION"

log "⬆️ Upgrading http-sink-pinned to $LATEST_VERSION with a config update: http-sink-default is not touched, no worker restart"
http_sink_config http-sink-pinned "\"connector.plugin.version\": \"$LATEST_VERSION\"," | playground connector create-or-update --connector http-sink-pinned
check_running_version http-sink-pinned "$LATEST_VERSION"

log "The upgraded connector resumes from its committed offsets: 5 new records, 15 responses in total (no duplicates)"
playground topic produce -t http-messages --nb-messages 5 << 'EOF'
{
    "id": "iteration.index",
    "name": "faker.internet.userName()",
    "email": "faker.internet.exampleEmail()"
}
EOF
playground topic consume --topic success-responses-http-sink-pinned --min-expected-messages 15 --timeout 60

playground connector status

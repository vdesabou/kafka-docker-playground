#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# KIP-898 plugin.discovery (Apache Kafka 3.6+): how a Connect worker finds its plugins at startup, what the
# hybrid_warn default warns about, what service_load does not see, and connect-plugin-path to fix it
if ! version_gt $TAG_BASE "7.5.99"
then
    logwarn "plugin.discovery and connect-plugin-path need CP 7.6 (Apache Kafka 3.6) or later"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

WORKER_CONFIG=/etc/kafka-connect/kafka-connect.properties

# scan times of the worker, from its startup logs
function scan_times () {
    # a restarted container keeps its log: the last line of each scanner is the one of the last startup
    playground container logs --container connect --no-follow --grep "Scanning plugins with" 2>/dev/null | sed -E 's/.*Scanning plugins with ([A-Za-z]+) took ([0-9]+) ms.*/\1 \2 ms/' | awk '{last[$1]=$0} END {for (s in last) print last[s]}' | sort -r | tr '\n' ' '
}

log "1️⃣ plugin.discovery=hybrid_warn (the default): the worker scans every jar of the plugin path (reflection), and also reads the ServiceLoader manifests to compare"
playground container get-properties --container connect | grep "plugin.discovery"
times=$(scan_times)
log "⏱️ $times"
if [[ "$times" != *ReflectionScanner* ]]
then
    logerror "❌ expected a reflection scan with hybrid_warn, got: $times"
    exit 1
fi
log "📋 the plugins without a manifest, that service_load would not see:"
playground container logs --container connect --no-follow 2>/dev/null | sed -n '/One or more plugins are missing ServiceLoader manifests/,/^\]/p' | grep -E "missing ServiceLoader|confluent-hub-components" | awk -F'\t' '/missing ServiceLoader/ {sub(/^.*WARN/, "WARN"); print; next} {print "   " $2 " " $4}' | cut -c1-200

log "2️⃣ connect-plugin-path list: which plugins of the plugin path have a manifest (hasManifest), and how many are compatible with service_load"
list_output=$(playground container exec --container connect --command "connect-plugin-path list --worker-config $WORKER_CONFIG 2>/dev/null" 2>/dev/null)
echo "$list_output" | awk -F'\t' '$1 == "pluginName" || $8 ~ /confluent-hub-components/ {print $1 "\t" $4 "\t" $5 "\t" $7}' | column -t -s $'\t'
echo "$list_output" | grep -E "^(Total|Loadable|Compatible) plugins:" | awk '!seen[$0]++'
compatible=$(echo "$list_output" | grep "^Compatible plugins:" | head -1 | awk -F'\t' '{print $2}' | tr -d ' ')
if [[ "$compatible" != "2" ]]
then
    logerror "❌ expected 2 plugins compatible with service_load (the JDBC connectors), got '$compatible'"
    exit 1
fi

log "Creating datagen-users (datagen has no manifest, the reflection scan found it)"
playground connector create-or-update --connector datagen-users << EOF
{
  "connector.class": "io.confluent.kafka.connect.datagen.DatagenConnector",
  "kafka.topic": "users",
  "quickstart": "users",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter": "org.apache.kafka.connect.json.JsonConverter",
  "value.converter.schemas.enable": "false",
  "max.interval": 1000,
  "iterations": -1,
  "tasks.max": "1"
}
EOF

log "3️⃣ plugin.discovery=service_load: only the manifests are read, no reflection scan"
playground container set-environment-variables --container connect --env "CONNECT_PLUGIN_DISCOVERY: service_load"
times=$(scan_times)
log "⏱️ $times"
if [[ "$times" == *ReflectionScanner* ]]
then
    logerror "❌ expected no reflection scan with service_load, got: $times"
    exit 1
fi
log "📋 the plugins the worker sees now: no datagen, no spooldir"
playground connector plugins
if playground connector plugins 2>/dev/null | grep -q "DatagenConnector"
then
    logerror "❌ the datagen connector is still listed with service_load"
    exit 1
fi

log "📋 the existing connector datagen-users, after the switch:"
sleep 5
playground connector status --connector datagen-users || true
datagen_state=$(playground connector status --connector datagen-users --json 2>/dev/null | jq -r '.[0].state // empty')
log "datagen-users is $datagen_state"
if [[ "$datagen_state" != "FAILED" ]]
then
    logerror "❌ expected datagen-users to be FAILED with service_load, got '$datagen_state'"
    exit 1
fi
log "📋 playground connector diagnose names the cause:"
diagnose_output=$(playground connector diagnose --connector datagen-users 2>&1 || true)
echo "$diagnose_output" | grep "🧩 the worker does not know" || true
if ! grep -q "plugin.discovery=service_load only loads the plugins that have a ServiceLoader manifest" <<< "$diagnose_output"
then
    logerror "❌ playground connector diagnose did not explain the missing manifest"
    exit 1
fi

log "📋 a new datagen connector is refused:"
set +e
playground connector create-or-update --connector datagen-users-2 > /tmp/datagen-users-2.log 2>&1 << EOF
{
  "connector.class": "io.confluent.kafka.connect.datagen.DatagenConnector",
  "kafka.topic": "users2",
  "quickstart": "users",
  "tasks.max": "1"
}
EOF
create_rc=$?
set -e
grep -o "Failed to find any class that implements Connector and which name matches [^,]*" /tmp/datagen-users-2.log | head -1
if [[ $create_rc -eq 0 ]] || ! grep -q "Failed to find any class that implements Connector" /tmp/datagen-users-2.log
then
    logerror "❌ expected the creation of a datagen connector to fail with service_load"
    cat /tmp/datagen-users-2.log
    exit 1
fi

log "📋 a converter of the classpath without a manifest (AvroConverter) still works: it is loaded by its class name, only the plugin listing misses it"
playground connector create-or-update --connector heartbeat-avro << EOF
{
  "connector.class": "org.apache.kafka.connect.mirror.MirrorHeartbeatConnector",
  "source.cluster.alias": "a",
  "target.cluster.alias": "b",
  "source.cluster.bootstrap.servers": "broker:9092",
  "target.cluster.bootstrap.servers": "broker:9092",
  "emit.heartbeats.interval.seconds": "2",
  "heartbeats.topic.replication.factor": "1",
  "key.converter": "io.confluent.connect.avro.AvroConverter",
  "key.converter.schema.registry.url": "http://schema-registry:8081",
  "value.converter": "io.confluent.connect.avro.AvroConverter",
  "value.converter.schema.registry.url": "http://schema-registry:8081"
}
EOF
playground topic consume --topic heartbeats --min-expected-messages 2 --timeout 60
playground connector delete --connector heartbeat-avro

log "4️⃣ connect-plugin-path sync-manifests: writes the missing manifests into each plugin (a shim jar), --dry-run first"
# as root: the plugin folder is a bind mount of the confluent-hub folder of the checkout, written by the plugin
# installation as root (on Linux, the appuser of the image cannot write there)
playground container exec --container connect --root --command "connect-plugin-path sync-manifests --worker-config $WORKER_CONFIG --dry-run 2>&1" 2>/dev/null | grep -vE "^\s+Add|^WARNING|^SLF4J"
sync_output=$(playground container exec --container connect --root --command "connect-plugin-path sync-manifests --worker-config $WORKER_CONFIG 2>&1" 2>/dev/null | grep -vE "^WARNING|^SLF4J")
echo "$sync_output" | grep -vE "^\s+Add"
if ! grep -q "All loadable plugins have accurate ServiceLoader manifests" <<< "$sync_output"
then
    logerror "❌ connect-plugin-path sync-manifests did not write the manifests"
    exit 1
fi

# a restart keeps the files written in the container (a recreate would start from the image again)
log "♻️ restarting connect, still with service_load"
playground container restart --container connect
log "⏱️ $(scan_times)"
if ! playground connector plugins 2>/dev/null | grep -q "DatagenConnector"
then
    logerror "❌ the datagen connector is not listed with service_load after sync-manifests"
    playground connector plugins
    exit 1
fi
log "✅ datagen is found by service_load now"
log "📋 the existing connector datagen-users is started again by the worker"
playground connector wait --connector datagen-users --state RUNNING --max-wait 120
playground topic consume --topic users --min-expected-messages 5 --timeout 60

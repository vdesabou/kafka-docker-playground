name="${args[--name]}"
verbose="${args[--verbose]}"

log "🗑️ Deleting client metrics subscription $name"
output=$(run_kafka_admin_tool kafka-client-metrics --delete --name "$name" 2>&1) || true
if echo "$output" | grep -qE "^Error|Exception"
then
    logerror "❌ Failed to delete client metrics subscription $name:"
    echo "$output" | grep -v -E "^[[:space:]]+at " | grep -E "Error|Exception" | head -3
    exit 1
fi
echo "$output" | grep -v -E "^$|SLF4J|log4j"
log "✅ Done"

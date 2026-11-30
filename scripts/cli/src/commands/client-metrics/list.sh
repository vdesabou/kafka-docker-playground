verbose="${args[--verbose]}"

log "📡 Listing client metrics subscriptions"
output=$(run_kafka_admin_tool kafka-client-metrics --list 2>&1) || true
if echo "$output" | grep -qE "^Error|Exception"
then
    logerror "❌ Failed to list client metrics subscriptions:"
    echo "$output" | grep -v -E "^[[:space:]]+at " | grep -E "Error|Exception" | head -3
    exit 1
fi
echo "$output" | grep -v -E "^$|SLF4J|log4j"

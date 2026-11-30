name="${args[--name]}"
verbose="${args[--verbose]}"

tool_args=(--describe)
if [[ -n "$name" ]]
then
    tool_args+=(--name "$name")
    log "🔬 Describing client metrics subscription $name"
else
    log "🔬 Describing all client metrics subscriptions"
fi
output=$(run_kafka_admin_tool kafka-client-metrics "${tool_args[@]}" 2>&1) || true
if echo "$output" | grep -qE "^Error|Exception"
then
    logerror "❌ Failed to describe client metrics subscription ${name:-(all)}:"
    echo "$output" | grep -v -E "^[[:space:]]+at " | grep -E "Error|Exception" | head -3
    exit 1
fi
output=$(echo "$output" | grep -v -E "^$|SLF4J|log4j")
if [[ -n "$name" ]] && [[ -z "$output" ]]
then
    logerror "❌ client metrics subscription $name not found (playground client-metrics list)"
    exit 1
fi
echo "$output"

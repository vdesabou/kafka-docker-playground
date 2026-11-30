name="${args[--name]}"
interval_ms="${args[--interval-ms]}"
verbose="${args[--verbose]}"
eval "metrics=(${args[--metric]})"
eval "matches=(${args[--match]})"

for m in "${metrics[@]}" "${matches[@]}"
do
    if [[ "$m" == *,* ]]
    then
        logerror "❌ $m: a comma is not allowed in a --metric or --match value (kafka-client-metrics splits on commas), pass it several times instead"
        exit 1
    fi
done
for m in "${matches[@]}"
do
    if [[ "$m" != *=* ]]
    then
        logerror "❌ --match $m: expected key=value (client_id, client_instance_id, client_software_name, client_software_version, client_source_address, client_source_port)"
        exit 1
    fi
done

metric_list=$(IFS=, ; echo "${metrics[*]}")
tool_args=(--alter --name "$name" --metrics "$metric_list" --interval "$interval_ms")
match_text="every client"
if [ ${#matches[@]} -gt 0 ]
then
    match_list=$(IFS=, ; echo "${matches[*]}")
    tool_args+=(--match "$match_list")
    match_text="$match_list"
fi

log "📡 Client metrics subscription $name: $metric_list every $interval_ms ms, for $match_text"
output=$(run_kafka_admin_tool kafka-client-metrics "${tool_args[@]}" 2>&1) || true
# kafka-client-metrics can exit 0 on errors, detect them from the output
if echo "$output" | grep -qE "^Error|Exception|ERROR"
then
    logerror "❌ Failed to create client metrics subscription $name:"
    echo "$output" | grep -v -E "^[[:space:]]+at " | grep -E "Error|Exception" | head -3
    exit 1
fi
echo "$output" | grep -v -E "^$|SLF4J|log4j"
playground client-metrics describe --name "$name"

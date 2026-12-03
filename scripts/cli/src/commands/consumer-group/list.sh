verbose="${args[--verbose]}"
state="${args[--state]}"
type="${args[--type]}"

list_args=(--list)
[[ -n "$state" ]] && list_args+=(--state)
[[ -n "$type" ]] && list_args+=(--type)
log "👥 Listing consumer groups"
output=$(run_kafka_admin_tool kafka-consumer-groups "${list_args[@]}")
echo "$output"

# kafka-consumer-groups does not list the streams groups (group.protocol=streams, KIP-1071): with --type, add them from
# kafka-streams-groups (CP 8.2 or later), with the same columns
if [[ -n "$type" ]]
then
    width=$(echo "$output" | head -1 | awk '{print index($0, "TYPE") - 1}')
    [[ "$width" -gt 0 ]] 2>/dev/null || width=51
    run_kafka_admin_tool kafka-streams-groups --list --state 2>/dev/null < /dev/null | awk -v w="$width" -v with_state="$state" '
        NR > 1 && NF >= 1 {
            if (with_state != "") printf "%-" w "s%-21s%s\n", $1, "Streams", $2
            else printf "%-" w "s%s\n", $1, "Streams"
        }' || true
fi

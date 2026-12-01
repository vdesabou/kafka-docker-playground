verbose="${args[--verbose]}"
state="${args[--state]}"
type="${args[--type]}"

list_args=(--list)
[[ -n "$state" ]] && list_args+=(--state)
[[ -n "$type" ]] && list_args+=(--type)
log "👥 Listing consumer groups"
run_kafka_admin_tool kafka-consumer-groups "${list_args[@]}"

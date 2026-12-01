link="${args[--link]}"
verbose="${args[--verbose]}"

list_args=(--list)
[[ -n "$link" ]] && list_args+=(--links "$link")

log "🪞 Listing mirror topics"
run_cluster_link_tool kafka-mirrors "${list_args[@]}" || exit 1

link="${args[--link]}"
verbose="${args[--verbose]}"

log "⚙️ Configs of cluster link $link"
run_cluster_link_tool kafka-configs --describe --cluster-link "$link" || exit 1

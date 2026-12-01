link="${args[--link]}"
verbose="${args[--verbose]}"

log "🔬 Describing cluster link $link"
run_cluster_link_tool kafka-cluster-links --describe --link "$link" || exit 1

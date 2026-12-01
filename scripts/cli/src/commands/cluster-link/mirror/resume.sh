topic="${args[--topic]}"
verbose="${args[--verbose]}"

log "▶️ Resuming mirror topic(s) $topic"
run_cluster_link_tool kafka-mirrors --unpause --topics "$topic" || exit 1
log "✅ Done"

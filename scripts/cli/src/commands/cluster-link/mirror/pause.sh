topic="${args[--topic]}"
verbose="${args[--verbose]}"

log "⏸️ Pausing mirror topic(s) $topic"
run_cluster_link_tool kafka-mirrors --pause --topics "$topic" || exit 1
log "✅ Done"

topic="${args[--topic]}"
verbose="${args[--verbose]}"

log "⬆️ Promoting mirror topic(s) $topic"
run_cluster_link_tool kafka-mirrors --promote --topics "$topic" || exit 1
log "✅ Done"

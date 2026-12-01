topic="${args[--topic]}"
verbose="${args[--verbose]}"

log "🚨 Failing over mirror topic(s) $topic"
run_cluster_link_tool kafka-mirrors --failover --topics "$topic" || exit 1
log "✅ Done"

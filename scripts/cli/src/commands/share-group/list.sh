verbose="${args[--verbose]}"

log "📬 Listing share groups"
run_kafka_admin_tool kafka-share-groups --list

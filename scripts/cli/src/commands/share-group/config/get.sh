group="${args[--group]}"
verbose="${args[--verbose]}"

log "⚙️ Configs of share group $group"
run_quota_kafka_configs $'--entity-type\tgroups\t--entity-name\t'"$group" --describe || exit 1

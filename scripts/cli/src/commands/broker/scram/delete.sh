user="${args[--user]}"
mechanism="${args[--mechanism]}"
verbose="${args[--verbose]}"

log "🗑️ Removing the $mechanism credential of user $user"
run_quota_kafka_configs $'--entity-type\tusers\t--entity-name\t'"$user" --alter --delete-config "$mechanism" || exit 1
playground broker scram list --user "$user"

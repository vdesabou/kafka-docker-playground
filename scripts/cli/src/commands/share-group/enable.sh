dlq="${args[--dlq]}"
verbose="${args[--verbose]}"

get_environment_used
level=1
[[ -n "$dlq" ]] && level=2

output=$(run_kafka_admin_subcommand_tool kafka-features describe 2>&1) || true
current=$(echo "$output" | grep "^Feature: share.version" | grep -oE "FinalizedVersionLevel: [0-9]+" | awk '{print $2}')
if [ -z "$(echo "$output" | grep "^Feature: share.version")" ]
then
    logerror "❌ the cluster does not know the share.version feature: share groups need CP 8.2 or later"
    exit 1
fi
if [[ -n "$current" ]] && [ "$current" -ge "$level" ]
then
    log "✅ share.version is already finalized at level $current"
    exit 0
fi

log "🔓 Finalizing feature share.version=$level"
output=$(run_kafka_admin_subcommand_tool kafka-features upgrade --feature "share.version=$level" 2>&1) || true
if echo "$output" | grep -qE "Error|Exception|failed"
then
    logerror "❌ could not finalize share.version=$level:"
    echo "$output" | grep -v -E "^[[:space:]]+at " | grep -E "Error|Exception|failed" | head -3
    if [ "$level" == "2" ]
    then
        logerror "   share.version=2 (dead-letter queues) needs CP 8.4 or later"
    fi
    exit 1
fi
echo "$output" | grep -v "^$"
log "✅ share.version is finalized at level $level"

user="${args[--user]}"
mechanism="${args[--mechanism]}"
password="${args[--password]}"
iterations="${args[--iterations]}"
verbose="${args[--verbose]}"

if [ "$iterations" -lt 4096 ]
then
    logerror "❌ --iterations must be 4096 at least (the minimum of SCRAM)"
    exit 1
fi

log "🔑 Setting the $mechanism credential of user $user"
run_quota_kafka_configs $'--entity-type\tusers\t--entity-name\t'"$user" --alter --add-config "$mechanism=[iterations=$iterations,password=$password]" || exit 1
playground broker scram list --user "$user"

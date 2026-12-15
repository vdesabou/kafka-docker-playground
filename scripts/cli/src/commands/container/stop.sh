containers="${args[--container]}"
timeout="${args[--timeout]}"

get_environment_used

# Convert space-separated string to array
IFS=' ' read -ra container_array <<< "$containers"

for container in "${container_array[@]}"
do
    resolved_container=$(resolve_container_name_for_environment "$container")
    if [[ "$environment" == cfk* ]]
    then
        log "🛑 Deleting pod ${resolved_container} (grace period ${timeout}s)"
        kubectl -n confluent delete pod "${resolved_container}" --grace-period="${timeout}"
    else
        log "🛑 Stopping docker container ${container} cleanly (SIGTERM, SIGKILL after ${timeout}s)"
        docker stop --time "${timeout}" ${resolved_container} > /dev/null
    fi
done

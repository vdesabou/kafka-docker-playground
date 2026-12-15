containers="${args[--container]}"

get_environment_used

if [[ "$environment" == cfk* ]]
then
    logerror "❌ playground container start is not supported with cfk: Kubernetes starts the pod again by itself"
    exit 1
fi

# Convert space-separated string to array
IFS=' ' read -ra container_array <<< "$containers"

for container in "${container_array[@]}"
do
    resolved_container=$(resolve_container_name_for_environment "$container")
    log "▶️ Starting docker container ${container}"
    docker start ${resolved_container} > /dev/null

    if [[ ${resolved_container} == connect* ]]
    then
        # the REST API of this worker, from inside its container (connect2 and connect3 have no fixed host port in
        # every environment): any HTTP answer (200, or 401 with basic auth) means the worker is up
        max_wait=300
        start_wait=$SECONDS
        log "⌛ Waiting up to $max_wait seconds for the REST API of ${resolved_container}"
        while true
        do
            http_code=$(docker exec "${resolved_container}" curl -s -o /dev/null -w '%{http_code}' --max-time 5 http://localhost:8083/connectors 2>/dev/null || true)
            if [[ -z "$http_code" ]] || [[ "$http_code" == "000" ]]
            then
                http_code=$(docker exec "${resolved_container}" curl -s -k -o /dev/null -w '%{http_code}' --max-time 5 https://localhost:8083/connectors 2>/dev/null || true)
            fi
            if [[ -n "$http_code" ]] && [[ "$http_code" != "000" ]]
            then
                log "🚦 ${resolved_container} REST API is up (HTTP $http_code, took $(( SECONDS - start_wait )) seconds)"
                break
            fi
            if [[ $(( SECONDS - start_wait )) -gt $max_wait ]]
            then
                logerror "❌ the REST API of ${resolved_container} is still not up after $max_wait seconds"
                exit 1
            fi
            sleep 2
        done
    fi
done

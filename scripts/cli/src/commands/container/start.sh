containers="${args[--container]}"
no_wait="${args[--no-wait]}"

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

    if [[ ${resolved_container} == connect* ]] && [[ -n "$no_wait" ]]
    then
        log "🚀 --no-wait: not waiting for the REST API of ${resolved_container} (playground connector worker-health tells what the worker is doing)"
    elif [[ ${resolved_container} == connect* ]]
    then
        # the REST API of this worker, from inside its container (connect2 and connect3 have no fixed host port in
        # every environment). GET /health (KIP-1017) when the worker has it: 200 means startup is done and the
        # herder thread answers. Before Apache Kafka 3.9 / CP 7.9 it is a 404, and any HTTP answer on /connectors
        # (200, or 401 with basic auth) is taken as "the worker is up", as before
        max_wait=300
        start_wait=$SECONDS
        endpoint="/health"
        http_404_since=""   # the loop runs once per container: no state from the previous one
        log "⌛ Waiting up to $max_wait seconds for the REST API of ${resolved_container}"
        while true
        do
            http_code=$(docker exec "${resolved_container}" curl -s -o /dev/null -w '%{http_code}' --max-time 10 "http://localhost:8083$endpoint" 2>/dev/null || true)
            if [[ -z "$http_code" ]] || [[ "$http_code" == "000" ]]
            then
                http_code=$(docker exec "${resolved_container}" curl -s -k -o /dev/null -w '%{http_code}' --max-time 10 "https://localhost:8083$endpoint" 2>/dev/null || true)
            fi
            # a 404 is also what the worker answers between the bind of its REST server and the registration of
            # its resources: only a 404 that lasts means a worker without the endpoint
            if [[ "$endpoint" == "/health" ]] && [[ "$http_code" == "404" ]]
            then
                [ -z "$http_404_since" ] && http_404_since=$SECONDS
                if [[ $(( SECONDS - http_404_since )) -gt 30 ]]
                then
                    log "🤷 ${resolved_container} has no GET /health endpoint (before Apache Kafka 3.9 / CP 7.9): waiting on /connectors instead"
                    endpoint="/connectors"
                fi
                sleep 2
                continue
            fi
            http_404_since=""
            if [[ "$endpoint" == "/health" ]] && [[ "$http_code" == "200" ]]
            then
                log "🚦 ${resolved_container} is healthy (GET /health, took $(( SECONDS - start_wait )) seconds)"
                break
            fi
            if [[ "$endpoint" == "/connectors" ]] && [[ -n "$http_code" ]] && [[ "$http_code" != "000" ]]
            then
                log "🚦 ${resolved_container} REST API is up (HTTP $http_code, took $(( SECONDS - start_wait )) seconds)"
                break
            fi
            if [[ $(( SECONDS - start_wait )) -gt $max_wait ]]
            then
                logerror "❌ the REST API of ${resolved_container} is still not up after $max_wait seconds (last answer on $endpoint: HTTP ${http_code:-none})"
                logerror "💡 playground connector worker-health says what the worker is doing (503 starting, 500 unhealthy), playground container logs --container ${resolved_container} --errors, playground container start --container ${resolved_container} --no-wait to start it without waiting"
                exit 1
            fi
            sleep 2
        done
    fi
done

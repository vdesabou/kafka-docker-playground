connector_type=$(playground state get run.connector_type)
if [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ] || [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ]
then
    logerror "❌ playground connector worker-health command is not supported with $connector_type connector"
    exit 1
fi

worker="${args[--worker]}"
wait_healthy="${args[--wait-healthy]}"
max_wait="${args[--max-wait]}"
json="${args[--json]}"

get_environment_used
get_connect_url_and_security

# scheme and host of the REST API, the port is the one of each worker
connect_scheme="${connect_url%%://*}"
connect_host="${connect_url#*://}"
connect_host="${connect_host%%:*}"

# the workers to check: container name and REST API url. On cfk and mdc there is a single url (a port-forward of the
# service on cfk), elsewhere connect / connect2 / connect3 publish 8083 / 8283 / 8383
worker_names=()
worker_urls=()
if [[ "$environment" == cfk* ]] || [[ "$environment" == mdc* ]]
then
    worker_names+=("connect")
    worker_urls+=("$connect_url")
else
    for candidate in connect:8083 connect2:8283 connect3:8383
    do
        candidate_container="${candidate%%:*}"
        candidate_port="${candidate##*:}"
        if is_container_running "$candidate_container"
        then
            worker_names+=("$candidate_container")
            worker_urls+=("$connect_scheme://$connect_host:$candidate_port")
        fi
    done
    if [ ${#worker_names[@]} -eq 0 ]
    then
        logerror "❌ no connect worker container is running (connect, connect2 or connect3)"
        exit 1
    fi
fi

if [[ -n "$worker" ]]
then
    found=""
    for i in "${!worker_names[@]}"
    do
        if [[ "${worker_names[$i]}" == "$worker" ]]
        then
            found="$i"
        fi
    done
    if [[ -z "$found" ]]
    then
        logerror "❌ worker $worker is not running, available: ${worker_names[*]}"
        exit 1
    fi
    single_name="${worker_names[$found]}"
    single_url="${worker_urls[$found]}"
    worker_names=("$single_name")
    worker_urls=("$single_url")
fi

# GET /health of one worker: connect_worker_health_probe (cli_function.sh), shared with
# 'playground container wait-for-connect-rest-api-ready'. The endpoint is meant to answer within 10 seconds;
# a worker whose herder thread is blocked can take longer, hence the 30 seconds given to curl
start_time=$SECONDS
while true
do
    all_healthy=1
    results_json="[]"
    output=""
    for i in "${!worker_names[@]}"
    do
        name="${worker_names[$i]}"
        url="${worker_urls[$i]}"
        connect_worker_health_probe "$url" 30
        case "$health_code" in
            200)
                output+="✅ $name: 200 $health_status - $health_message"$'\n'
            ;;
            503)
                all_healthy=0
                output+="⏳ $name: 503 ${health_status:-starting} - ${health_message:-Worker is still starting up}"$'\n'
                output+="   startup is not finished: the worker is reading its internal topics and joining the group, and every other endpoint fails meanwhile"$'\n'
            ;;
            500)
                all_healthy=0
                output+="❌ $name: 500 ${health_status:-unhealthy} - ${health_message:-Worker was unable to handle this request and may be unable to handle other requests}"$'\n'
                output+="   startup is done but the herder thread did not answer within 10 seconds: it is blocked, and the /connectors endpoints hang or time out too"$'\n'
            ;;
            404)
                all_healthy=0
                output+="🤷 $name: 404 - no GET /health endpoint: a worker before Apache Kafka 3.9 / CP 7.9 (KIP-1017), or one that has just bound its REST port and not registered its resources yet"$'\n'
            ;;
            000)
                all_healthy=0
                output+="💀 $name: no answer from $url/health (the REST API does not listen, the container is starting or gone)"$'\n'
            ;;
            *)
                all_healthy=0
                output+="❓ $name: $health_code ${health_status:-} - ${health_message:-$health_body}"$'\n'
            ;;
        esac
        results_json=$(echo "$results_json" | jq \
            --arg worker "$name" \
            --arg url "$url/health" \
            --arg code "$health_code" \
            --arg status "$health_status" \
            --arg message "$health_message" \
            '. + [{worker: $worker, url: $url, http_code: ($code | tonumber), status: (if $status == "" then null else $status end), message: (if $message == "" then null else $message end), healthy: ($code == "200")}]')
    done

    if [ $all_healthy -eq 1 ] || [[ -z "$wait_healthy" ]] || [ $((SECONDS - start_time)) -ge $max_wait ]
    then
        break
    fi
    if [[ -z "$json" ]]
    then
        log "⏳ not every worker is healthy yet, waiting... ($((SECONDS - start_time))s/${max_wait}s)"
    fi
    sleep 5
done

if [[ -n "$json" ]]
then
    echo "$results_json" | jq .
    [ $all_healthy -eq 1 ] && exit 0 || exit 1
fi

log "🩺 Health of the Connect worker(s) (GET /health, KIP-1017)"
printf "%s" "$output"
if [ $all_healthy -eq 1 ]
then
    exit 0
fi
log "💡 a worker that is not healthy: playground container logs --container <worker> --errors, playground broker health (the worker needs the brokers to read its internal topics), playground debug thread-dump --container <worker> when it is blocked"
exit 1

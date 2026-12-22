eval "workers=(${args[--worker]})"
verbose="${args[--verbose]}"
output_json="${args[--json]}"

# --json: the JSON result is the only thing on stdout (fd 3), the log lines go to stderr
if [[ -n "$output_json" ]]
then
    exec 3>&1 1>&2
fi

get_environment_used
if [[ "$environment" == cfk* ]] || [[ "$environment" == "ccloud" ]]
then
    logerror "❌ playground connect describe reads the logs of the worker containers: not supported with $environment"
    exit 1
fi

tool_dir="$root_folder/tools/connect-describe"
if [[ ${#workers[@]} -eq 0 ]]
then
    if is_mdc_environment
    then
        get_connect_container
        workers=("$connect_container")
    else
        for w in connect connect2 connect3
        do
            is_container_running "$w" && workers+=("$w")
        done
    fi
fi
if [[ ${#workers[@]} -eq 0 ]]
then
    logerror "❌ no connect worker is running"
    exit 1
fi

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
if [ -z "$PG_VERBOSE_MODE" ]
then
    trap 'rm -rf $tmp_dir' EXIT
else
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi

log "🏗️ Reading the worker group of ${workers[*]}"
for w in "${workers[@]}"
do
    if ! docker inspect "$w" > /dev/null 2>&1
    then
        logerror "❌ container $w does not exist"
        exit 1
    fi
    mkdir -p "$tmp_dir/workers/$w"
    playground container get-properties -c "$w" 2> /dev/null | grep -v -E '^\S*[0-9]{2}:[0-9]{2}:[0-9]{2} ' > "$tmp_dir/workers/$w/properties" || true
    # the group lines of the log, since the container was created (docker logs keeps the restarts)
    docker logs "$w" 2>&1 | grep -E "Kafka Connect (distributed )?worker initializ|Kafka Connect started|Rebalance started|Joined group at generation|Finished starting connectors and tasks|Broker coordinator was unreachable" > "$tmp_dir/workers/$w/log" || true
done
config_topic=$(grep -E '^config\.storage\.topic=' "$tmp_dir/workers/${workers[0]}/properties" | cut -d= -f2 | tr -d '\r')
offset_topic=$(grep -E '^offset\.storage\.topic=' "$tmp_dir/workers/${workers[0]}/properties" | cut -d= -f2 | tr -d '\r')
status_topic=$(grep -E '^status\.storage\.topic=' "$tmp_dir/workers/${workers[0]}/properties" | cut -d= -f2 | tr -d '\r')
config_topic=${config_topic:-connect-configs}
offset_topic=${offset_topic:-connect-offsets}
status_topic=${status_topic:-connect-status}

# connectors and tasks, from the REST API
set +e
get_connect_url_and_security
handle_onprem_connect_rest_api "curl $security -s \"$connect_url/connectors?expand=status\"" > /dev/null 2>&1
if echo "$curl_output" | jq -e 'type == "object"' > /dev/null 2>&1
then
    echo "$curl_output" > "$tmp_dir/rest.json"
fi
set -e

# GET /health of each worker (KIP-1017): a worker can answer /connectors from memory while its herder thread is blocked
playground connect health --json > "$tmp_dir/health.json" 2> /dev/null || true

log "📦 Describing the internal topics $config_topic, $offset_topic, $status_topic"
for t in "$config_topic" "$offset_topic" "$status_topic"
do
    run_kafka_admin_tool kafka-topics --describe --topic "$t" >> "$tmp_dir/topics.txt" 2>&1 || true
done
get_broker_ids 2> /dev/null | grep -c . > "$tmp_dir/brokers" || true
read_internal_topic "$config_topic" "$tmp_dir/config.err" raw > "$tmp_dir/config.records" 2> /dev/null || true

set +e
if [[ -n "$output_json" ]]
then
    python3 -I "$tool_dir/connect_describe.py" describe --dir "$tmp_dir" --now "$(($(date +%s) * 1000))" --json >&3
else
    python3 -I "$tool_dir/connect_describe.py" describe --dir "$tmp_dir" --now "$(($(date +%s) * 1000))"
fi
ret=$?
set -e
if [[ -z "$output_json" ]]
then
    log "🎓 history of the config topic: playground connect config-topic, of one connector: playground connector history --connector <name>"
fi
exit $ret

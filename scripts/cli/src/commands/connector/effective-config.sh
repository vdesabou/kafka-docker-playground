connector="${args[--connector]}"
client="${args[--client]}"
task="${args[--task]}"
show_all="${args[--all]}"
worker_config="${args[--worker-config]}"
connector_config="${args[--connector-config]}"
verbose="${args[--verbose]}"
output_json="${args[--json]}"
eval "keys=(${args[--key]})"
eval "log_files=(${args[--log-file]})"

# --json: the JSON result is the only thing on stdout (fd 3), the log lines go to stderr
if [[ -n "$output_json" ]]
then
    exec 3>&1 1>&2
fi

if ! command -v python3 > /dev/null 2>&1
then
    logerror "❌ python3 is required to read the client configs"
    exit 1
fi

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
if [ -z "$PG_VERBOSE_MODE" ]
then
    trap 'rm -rf $tmp_dir' EXIT
else
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi

py_args=()
nb_logs=0

# add a log file to read: name shown in the output, path
function add_log () {
    local name="$1" path="$2"
    if [[ "$path" == *.gz ]]
    then
        local unzipped
        unzipped="$tmp_dir/$(basename "$path" .gz).$nb_logs"
        if ! gzip -dc "$path" > "$unzipped" 2>/dev/null
        then
            logwarn "⚠️ could not decompress $path: skipped"
            return
        fi
        path="$unzipped"
    fi
    py_args+=(--log "$name=$path")
    nb_logs=$((nb_logs+1))
}

if [[ ${#log_files[@]} -gt 0 ]]
then
    # offline: a customer log, or a folder of logs
    for log_file in "${log_files[@]}"
    do
        log_file="${log_file/#\~/$HOME}"
        if [[ -d "$log_file" ]]
        then
            while IFS= read -r f
            do
                add_log "${f#"$log_file"/}" "$f"
            done < <(find "$log_file" -type f \( -name '*.log' -o -name '*.log.*' -o -name '*.txt' -o -name '*.out' \) | sort)
        elif [[ -f "$log_file" ]]
        then
            add_log "$(basename "$log_file")" "$log_file"
        else
            logerror "❌ --log-file $log_file does not exist"
            exit 1
        fi
    done
    if [[ $nb_logs -eq 0 ]]
    then
        logerror "❌ no log file found in ${log_files[*]}"
        exit 1
    fi
    log "📄 reading the client configs logged in $nb_logs file(s)"
else
    connector_type=$(playground state get run.connector_type)
    if [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ]
    then
        logerror "❌ fully managed and custom connectors: the logs of the workers are not available, so the client configs are not visible"
        logerror "   for a customer log, use --log-file"
        exit 1
    fi
    environment=$(playground state get run.environment)
    if [[ "$environment" == cfk* ]]
    then
        pods=$(kubectl -n confluent get pods -o name 2>/dev/null | sed 's|^pod/||' | grep -E '^connect(-[a-z]+)?-[0-9]+$' || true)
        if [[ -z "$pods" ]]
        then
            logerror "❌ no connect pod is running"
            exit 1
        fi
        for pod in $pods
        do
            kubectl -n confluent logs "$pod" -c connect > "$tmp_dir/$pod.log" 2>/dev/null || kubectl -n confluent logs "$pod" > "$tmp_dir/$pod.log" 2>/dev/null || true
            add_log "$pod" "$tmp_dir/$pod.log"
            if [[ -z "$worker_config" ]]
            then
                for f in /opt/confluentinc/etc/connect/connect.properties /mnt/config/connect/connect.properties
                do
                    if kubectl -n confluent exec "$pod" -c connect -- cat "$f" > "$tmp_dir/worker.properties" 2>/dev/null && [[ -s "$tmp_dir/worker.properties" ]]
                    then
                        worker_config="$tmp_dir/worker.properties"
                        break
                    fi
                done
            fi
        done
    else
        containers=()
        if is_mdc_environment
        then
            get_connect_container
            containers=("$connect_container")
        else
            for worker in connect connect2 connect3
            do
                if is_container_running "$worker"
                then
                    containers+=("$worker")
                fi
            done
        fi
        if [[ ${#containers[@]} -eq 0 ]]
        then
            logerror "❌ no connect container is running (use --log-file for a customer log)"
            exit 1
        fi
        for container in "${containers[@]}"
        do
            docker logs "$container" > "$tmp_dir/$container.log" 2>&1 || true
            add_log "$container" "$tmp_dir/$container.log"
            if [[ -z "$worker_config" ]]
            then
                # written by the cp-kafka-connect image from the CONNECT_* variables
                for f in /etc/kafka-connect/kafka-connect.properties /etc/kafka/connect-distributed.properties
                do
                    if docker exec "$container" cat "$f" > "$tmp_dir/worker.properties" 2>/dev/null && [[ -s "$tmp_dir/worker.properties" ]]
                    then
                        worker_config="$tmp_dir/worker.properties"
                        break
                    fi
                done
            fi
        done
    fi
    log "🗂️ reading the client configs logged by ${nb_logs} connect worker(s)"

    # the configs of the running connectors, for the *.override.* origins
    if [[ -n "$connector" ]]
    then
        connectors="$connector"
    else
        connectors=$(playground get-connector-list 2>/dev/null || true)
    fi
    for c in $connectors
    do
        if get_connector_config_json "$c" > /dev/null 2>&1 && [[ -n "$curl_output" ]]
        then
            echo "$curl_output" > "$tmp_dir/connector-$c.json"
            py_args+=(--connector-config "$c=$tmp_dir/connector-$c.json")
        fi
    done
fi

if [[ -n "$connector_config" ]] && [[ ${#log_files[@]} -gt 0 ]]
then
    if ! normalize_connector_config "$(cat "$connector_config")" "$connector"
    then
        logerror "❌ --connector-config: $NORMALIZED_ERROR"
        exit 1
    fi
    name="${connector:-$NORMALIZED_NAME}"
    if [[ -z "$name" ]]
    then
        logerror "❌ --connector-config: the config has no name, give --connector"
        exit 1
    fi
    echo "$NORMALIZED_CONFIG" > "$tmp_dir/connector-config.json"
    py_args+=(--connector-config "$name=$tmp_dir/connector-config.json")
elif [[ -n "$connector_config" ]]
then
    logwarn "⚠️ --connector-config is only used with --log-file: the config of the running connector is read instead"
fi

if [[ -n "$worker_config" ]]
then
    py_args+=(--worker-config "$worker_config")
fi
[[ -n "$connector" ]] && py_args+=(--connector "$connector")
[[ -n "$client" ]] && py_args+=(--client "$client")
[[ -n "$task" ]] && py_args+=(--task "$task")
[[ -n "$show_all" ]] && py_args+=(--all)
for k in "${keys[@]}"
do
    py_args+=(--key "$k")
done

if [[ -n "$verbose" ]]
then
    log "🐞 python3 -I $root_folder/tools/effective-config/effective_config.py ${py_args[*]}"
fi

set +e
if [[ -n "$output_json" ]]
then
    python3 -I "$root_folder/tools/effective-config/effective_config.py" "${py_args[@]}" --json >&3
else
    python3 -I "$root_folder/tools/effective-config/effective_config.py" "${py_args[@]}"
fi
ret=$?
set -e
exit $ret

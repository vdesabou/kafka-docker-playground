connector="${args[--connector]}"
config_topic="${args[--config-topic]}"
limit="${args[--limit]}"
verbose="${args[--verbose]}"
output_json="${args[--json]}"

# --json: the JSON result is the only thing on stdout (fd 3), the log lines go to stderr
if [[ -n "$output_json" ]]
then
    exec 3>&1 1>&2
fi

get_environment_used
connector_type=$(playground state get run.connector_type)
if [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ]
then
    logerror "❌ the config topic of a $connector_type connector cluster is not readable"
    exit 1
fi
if [[ "$environment" == "ccloud" ]]
then
    get_kafka_docker_playground_dir
    if [ ! -f $KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/env.delta ] || [ ! -f $KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/ak-tools-ccloud.delta ]
    then
        logerror "❌ $KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/env.delta or ak-tools-ccloud.delta has not been generated"
        exit 1
    fi
fi

tool_dir="$root_folder/tools/connect-describe"
if [[ -z "$config_topic" ]]
then
    connect_container="connect"
    [[ "$environment" == cfk* ]] && connect_container="connect-0"
    [[ "$environment" == mdc* ]] && get_connect_container
    config_topic=$(playground container get-properties -c "$connect_container" 2> /dev/null | grep -E "^config\.storage\.topic=" | cut -d= -f2 | tr -d '\r' || true)
    config_topic=${config_topic:-connect-configs}
fi

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
trap 'rm -rf $tmp_dir' EXIT

log "📜 Reading the config topic $config_topic"
read_internal_topic "$config_topic" "$tmp_dir/config.err" raw > "$tmp_dir/config.records"
if [[ ! -s "$tmp_dir/config.records" ]]
then
    logerror "❌ No record found in $config_topic: wrong topic name? (--config-topic)"
    errors=$(grep -v -E "^WARNING:|KIP-848|^Processed a total of|^[[:space:]]+at |TimeoutException|Error processing message, terminating consumer process" "$tmp_dir/config.err" 2> /dev/null | sort -u | tail -10)
    if [[ -n "$errors" ]]
    then
        logerror "❌ the consumer reported:"
        echo "$errors"
    fi
    exit 1
fi

py_args=(config-topic --records "$tmp_dir/config.records" --limit "${limit:-50}" --now "$(($(date +%s) * 1000))")
[[ -n "$connector" ]] && py_args+=(--connector "$connector")
set +e
if [[ -n "$output_json" ]]
then
    python3 -I "$tool_dir/connect_describe.py" "${py_args[@]}" --json >&3
else
    python3 -I "$tool_dir/connect_describe.py" "${py_args[@]}"
fi
ret=$?
set -e
exit $ret

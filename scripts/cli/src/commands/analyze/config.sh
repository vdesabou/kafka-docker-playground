eval "file_array=(${args[--file]})"
eval "container_array=(${args[--container]})"
sample="${args[--sample]}"
type="${args[--type]}"
brokers="${args[--brokers]}"
verbose="${args[--verbose]}"
output_json="${args[--json]}"

# --json: the JSON result is the only thing on stdout (fd 3), the log lines go to stderr
if [[ -n "$output_json" ]]
then
    exec 3>&1 1>&2
fi

nb_modes=0
[[ ${#file_array[@]} -gt 0 ]] && nb_modes=$((nb_modes + 1))
[[ ${#container_array[@]} -gt 0 ]] && nb_modes=$((nb_modes + 1))
[[ -n "$sample" ]] && nb_modes=$((nb_modes + 1))
if [[ $nb_modes -ne 1 ]]
then
    logerror "❌ Provide one of --file, --container and --sample"
    exit 1
fi

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
if [ -z "$PG_VERBOSE_MODE" ]
then
    trap 'rm -rf $tmp_dir' EXIT
else
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi

analyzer_dir="$root_folder/tools/config-lint"
py_args=()
from_folder=0

if [[ -n "$sample" ]]
then
    for f in "$analyzer_dir"/samples/*.properties
    do
        py_args+=(--file "samples/$(basename "$f")=$f")
    done
    log "🧪 linting the samples of tools/config-lint/samples"
elif [[ ${#file_array[@]} -gt 0 ]]
then
    for file in "${file_array[@]}"
    do
        file="${file/#\~/$HOME}"
        if [[ -d "$file" ]]
        then
            # a bundle: every .properties, except the logging and JAAS files
            while IFS= read -r f
            do
                py_args+=(--file "${f#"$file"/}=$f")
                from_folder=1
            done < <(find "$file" -type f -name '*.properties' ! -iname '*log4j*' ! -iname '*logging*' ! -iname '*jaas*' | sort)
        elif [[ -f "$file" ]]
        then
            py_args+=(--file "$(basename "$file")=$file")
        else
            logerror "❌ --file $file does not exist"
            exit 1
        fi
    done
else
    # the properties file the confluent images write from their environment variables
    environment=$(playground state get run.environment)
    for container in "${container_array[@]}"
    do
        out="$tmp_dir/$container.properties"
        found=""
        if [[ "$environment" == cfk* ]]
        then
            pod="$container"
            [[ "$pod" =~ -[0-9]+$ ]] || pod="$container-0"
            for f in /opt/confluentinc/etc/connect/connect.properties /opt/confluentinc/etc/kafka/kafka.properties /opt/confluentinc/etc/kraftcontroller/kraftcontroller.properties
            do
                if kubectl -n confluent exec "$pod" -- cat "$f" > "$out" 2>/dev/null && [[ -s "$out" ]]
                then
                    found="$pod:$f"
                    break
                fi
            done
        else
            if ! is_container_running "$container"
            then
                logerror "❌ container $container is not running"
                exit 1
            fi
            for f in /etc/kafka-connect/kafka-connect.properties /etc/kafka/kafka.properties /etc/kafka/server.properties /etc/kafka/connect-distributed.properties
            do
                if docker exec "$container" cat "$f" > "$out" 2>/dev/null && [[ -s "$out" ]]
                then
                    found="$container:$f"
                    break
                fi
            done
        fi
        if [[ -z "$found" ]]
        then
            logerror "❌ no worker or broker properties file found in $container"
            exit 1
        fi
        log "🐳 linting $found"
        py_args+=(--file "$found=$out")
    done
    # the size of the running cluster, for the replication factors
    if [[ -z "$brokers" ]] && [[ "$environment" != cfk* ]] && [[ "$environment" != "ccloud" ]]
    then
        nb_brokers=$(get_broker_ids 2>/dev/null | grep -c . || true)
        if [[ "$nb_brokers" -gt 0 ]]
        then
            brokers="$nb_brokers"
        fi
    fi
fi

[[ $from_folder -eq 1 ]] && py_args+=(--skip-unknown)
[[ -n "$type" ]] && py_args+=(--type "$type")
[[ -n "$brokers" ]] && py_args+=(--brokers "$brokers")

if [[ -n "$verbose" ]]
then
    log "🐞 python3 -I $analyzer_dir/config_lint.py ${py_args[*]}"
fi

set +e
if [[ -n "$output_json" ]]
then
    python3 -I "$analyzer_dir/config_lint.py" "${py_args[@]}" --json >&3
else
    python3 -I "$analyzer_dir/config_lint.py" "${py_args[@]}"
fi
ret=$?
set -e
exit $ret

eval "containers=(${args[--container]})"
token_endpoint_url="${args[--token-endpoint-url]}"
client_id="${args[--client-id]}"
client_secret="${args[--client-secret]}"
scope="${args[--scope]}"
verbose="${args[--verbose]}"
output_json="${args[--json]}"

# --json: the JSON result is the only thing on stdout (fd 3), the log lines go to stderr
if [[ -n "$output_json" ]]
then
    exec 3>&1 1>&2
fi

get_environment_used
if [[ "$environment" == cfk* ]]
then
    logerror "❌ playground debug oauth is not supported with cfk yet"
    exit 1
fi
if ! command -v python3 > /dev/null 2>&1
then
    logerror "❌ python3 is required"
    exit 1
fi

tool_dir="$root_folder/tools/oauth-check"
container="${containers[0]}"
if ! docker inspect "$container" > /dev/null 2>&1
then
    logerror "❌ container $container does not exist"
    exit 1
fi
# up for docker exec: docker says Running=true for a container that restarts
function is_up () {
    [[ "$(docker inspect -f '{{.State.Running}} {{.State.Restarting}}' "$1" 2>/dev/null)" == "true false" ]] && is_container_running "$1"
}

# docker network for a sidecar: the network namespace of the container, or its docker network when it is not up
function sidecar_network () {
    if is_up "$1"
    then
        echo "container:$1"
    else
        docker inspect -f '{{range $k, $v := .NetworkSettings.Networks}}{{$k}} {{end}}' "$1" | awk '{print $1}'
    fi
}

# clock of a container: date in it, or this machine + the libfaketime offset of playground debug clock when it is
# not up (a clock shifted ahead makes the login fail, so the container restarts)
function container_epoch () {
    local c="$1" e rc_file rc=""
    if is_up "$c"
    then
        e=$(docker exec "$c" date +%s 2>/dev/null || true)
        [[ "$e" =~ ^[0-9]+$ ]] && { echo "$e"; return; }
    fi
    rc_file=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$c" 2>/dev/null | sed -n -e 's/^FAKETIME_TIMESTAMP_FILE=//p' | head -1)
    if [[ -n "$rc_file" ]]
    then
        rc=$(docker cp "$c:$rc_file" - 2>/dev/null | tar -xO 2>/dev/null || true)
    fi
    python3 -I "$tool_dir/oauth_check.py" clock --faketime "$rc" --host-now "$(date +%s)"
}

# a container that crash-loops on its OAuth login is the usual case: read its files with docker cp and run the
# sidecar on its docker network
network=$(sidecar_network "$container")
if ! is_up "$container"
then
    logwarn "⚠️ $container is not running ($(docker inspect -f '{{.State.Status}}' "$container")): files read with docker cp, checks run on the docker network ${network:-?}"
    if [[ -z "$network" ]]
    then
        logerror "❌ no docker network found for $container"
        exit 1
    fi
fi

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
# the folder holds the client secrets and the tokens: always deleted
trap 'rm -rf $tmp_dir' EXIT

# the properties file, java command lines + environment, and the kafka-clients version of a container
function collect_container_files () {
    local c="$1" dir="$2" name="$3" f jar=""
    mkdir -p "$dir"
    # docker cp also works when the container is stopped or restarting
    for f in /etc/kafka-connect/kafka-connect.properties /etc/kafka/kafka.properties /etc/kafka/server.properties /etc/kafka/connect-distributed.properties /etc/schema-registry/schema-registry.properties
    do
        if docker cp -L "$c:$f" "$dir/$name.properties" > /dev/null 2>&1 && [[ -s "$dir/$name.properties" ]]
        then
            break
        fi
        rm -f "$dir/$name.properties"
    done
    # shellcheck disable=SC2016
    {
        if is_up "$c"
        then
            docker exec "$c" sh -c 'for p in /proc/[0-9]*; do tr "\0" " " < "$p/cmdline" 2>/dev/null; echo; done' 2>/dev/null | grep -i java
        fi
        docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$c" 2>/dev/null
    } > "$dir/$name.runtime" || true
    if is_up "$c"
    then
        jar=$(docker exec "$c" sh -c 'ls /usr/share/java/kafka/kafka-clients-*.jar /usr/share/java/cp-base-new/kafka-clients-*.jar /opt/kafka/libs/kafka-clients-*.jar 2>/dev/null | head -1' 2>/dev/null || true)
    fi
    if [[ -n "$jar" ]]
    then
        basename "$jar" .jar | sed -e 's/^kafka-clients-//' > "$dir/$name.kafka_version"
    else
        # the tag of a Confluent image is the CP version
        docker inspect -f '{{.Config.Image}}' "$c" 2>/dev/null | sed -n -e 's/^.*:\([0-9][0-9.]*\).*$/\1/p' > "$dir/$name.kafka_version" || true
    fi
}

collect_container_files "$container" "$tmp_dir/target" "x"
mv "$tmp_dir/target/x.properties" "$tmp_dir/target/properties" 2>/dev/null || true
mv "$tmp_dir/target/x.runtime" "$tmp_dir/target/runtime" 2>/dev/null || true
mv "$tmp_dir/target/x.kafka_version" "$tmp_dir/target/kafka_version" 2>/dev/null || true
for broker in broker broker2 broker3 broker4
do
    if [[ "$broker" != "$container" ]] && is_container_running "$broker"
    then
        collect_container_files "$broker" "$tmp_dir/target/brokers" "$broker"
    fi
done

plan_args=(plan --dir "$tmp_dir/target" --secrets-dir "$tmp_dir/oc")
[[ -n "$token_endpoint_url" ]] && plan_args+=(--token-endpoint-url "$token_endpoint_url")
[[ -n "$client_id" ]] && plan_args+=(--client-id "$client_id")
[[ -n "$client_secret" ]] && plan_args+=(--client-secret "$client_secret")
[[ -n "$scope" ]] && plan_args+=(--scope "$scope")
if ! python3 -I "$tool_dir/oauth_check.py" "${plan_args[@]}" > "$tmp_dir/plan.json"
then
    logerror "❌ could not read the OAuth settings of $container"
    exit 1
fi
if [[ -n "$verbose" ]]
then
    log "🐞 plan (no secret in it): $(jq -c . "$tmp_dir/plan.json")"
fi

results="$tmp_dir/results.txt"
: > "$results"
mkdir -p "$tmp_dir/out"
chmod 777 "$tmp_dir/out"

entries=$(jq -r '.entries | to_entries[] | select(.value.kind == "client_credentials" and .value.token_url != "") | "\(.key)|\(.value.token_url)|\(.value.client_id)|\(.value.scope)"' "$tmp_dir/plan.json")
if [[ -n "$entries" ]]
then
    log "🔑 asking a token from $container for each OAuth client (sidecar container on its network)"
    if ! docker run --rm --network "$network" \
        -v "$tmp_dir/oc:/oc:ro" -v "$tmp_dir/out:/out" -v "$tool_dir/check.sh:/check.sh:ro" \
        -e "OC_ENTRIES=$entries" \
        --entrypoint bash $PLAYGROUND_NETSHOOT_IMAGE /check.sh >> "$results" 2> "$tmp_dir/sidecar.err"
    then
        logerror "❌ the check container failed: $(tail -1 "$tmp_dir/sidecar.err")"
        exit 1
    fi
fi
now=$(container_epoch "$container")

broker_now=""
broker_container=$(jq -r '.broker.container // empty' "$tmp_dir/plan.json")
[[ "$broker_container" == "target" ]] && broker_container="$container"
jwks_url=$(jq -r '.broker.jwks_url // empty' "$tmp_dir/plan.json")
if [[ -n "$broker_container" ]] && [[ -n "$jwks_url" ]]
then
    log "🛡️  fetching the JWKS from $broker_container"
    broker_network=$(sidecar_network "$broker_container")
    if [[ -z "$broker_network" ]]
    then
        logerror "❌ no docker network found for $broker_container"
        exit 1
    fi
    is_up "$broker_container" || logwarn "⚠️ $broker_container is not running: JWKS fetched from its docker network $broker_network"
    if ! docker run --rm --network "$broker_network" \
        -v "$tmp_dir/out:/out" -v "$tool_dir/check.sh:/check.sh:ro" \
        -e "OC_JWKS=$jwks_url" \
        --entrypoint bash $PLAYGROUND_NETSHOOT_IMAGE /check.sh >> "$results" 2> "$tmp_dir/sidecar.err"
    then
        logerror "❌ the check container failed: $(tail -1 "$tmp_dir/sidecar.err")"
        exit 1
    fi
    broker_now=$(container_epoch "$broker_container")
fi

render_args=(render --plan "$tmp_dir/plan.json" --results "$results" --out-dir "$tmp_dir/out" --now "$now")
[[ -n "$broker_now" ]] && render_args+=(--broker-now "$broker_now")
set +e
if [[ -n "$output_json" ]]
then
    python3 -I "$tool_dir/oauth_check.py" "${render_args[@]}" --json >&3
else
    python3 -I "$tool_dir/oauth_check.py" "${render_args[@]}"
fi
ret=$?
set -e
exit $ret

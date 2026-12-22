eval "containers=(${args[--container]})"
principal="${args[--principal]}"
keytab="${args[--keytab]}"
service_name="${args[--service-name]}"
bootstrap_server="${args[--bootstrap-server]}"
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
    logerror "❌ playground debug kerberos is not supported with cfk yet"
    exit 1
fi
if ! command -v python3 > /dev/null 2>&1
then
    logerror "❌ python3 is required"
    exit 1
fi

tool_dir="$root_folder/tools/kerberos-check"
container="${containers[0]}"
if ! is_container_running "$container"
then
    logerror "❌ container $container is not running"
    exit 1
fi

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
if [ -z "$PG_VERBOSE_MODE" ]
then
    trap 'rm -rf $tmp_dir' EXIT
else
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi

# read the files of a container that say how its JVM authenticates: properties, java command lines, environment,
# JAAS file of -Djava.security.auth.login.config
function collect_container_files () {
    local c="$1" dir="$2" f jaas
    mkdir -p "$dir"
    for f in /etc/kafka-connect/kafka-connect.properties /etc/kafka/kafka.properties /etc/kafka/server.properties /etc/kafka/connect-distributed.properties
    do
        if docker exec "$c" cat "$f" > "$dir/properties" 2>/dev/null && [[ -s "$dir/properties" ]]
        then
            break
        fi
    done
    docker exec "$c" env > "$dir/env" 2>/dev/null || true
    # shellcheck disable=SC2016
    docker exec "$c" sh -c 'for p in /proc/[0-9]*; do tr "\0" " " < "$p/cmdline" 2>/dev/null; echo; done' 2>/dev/null | grep -i java > "$dir/cmdline" || true
    jaas=$(cat "$dir/cmdline" "$dir/env" | grep -o -- '-Djava.security.auth.login.config=[^ ]*' | head -1 | cut -d= -f2 | tr -d "\"'")
    if [[ -n "$jaas" ]]
    then
        docker exec "$c" cat "$jaas" > "$dir/jaas" 2>/dev/null || true
    fi
}

collect_container_files "$container" "$tmp_dir/target"
# the local brokers: their advertised hosts (the service principals the clients need) and their keytabs (kvno)
mkdir -p "$tmp_dir/target/brokers" "$tmp_dir/kc/brokers"
for broker in broker broker2 broker3 broker4
do
    if [[ "$broker" != "$container" ]] && is_container_running "$broker"
    then
        collect_container_files "$broker" "$tmp_dir/$broker"
        cp "$tmp_dir/$broker/properties" "$tmp_dir/target/brokers/$broker.properties" 2>/dev/null || true
    fi
done

plan_args=(plan --dir "$tmp_dir/target")
[[ -n "$principal" ]] && plan_args+=(--principal "$principal")
[[ -n "$keytab" ]] && plan_args+=(--keytab "$keytab")
[[ -n "$service_name" ]] && plan_args+=(--service-name "$service_name")
[[ -n "$bootstrap_server" ]] && plan_args+=(--bootstrap-server "$bootstrap_server")
if ! python3 -I "$tool_dir/kerberos_check.py" "${plan_args[@]}" > "$tmp_dir/plan.json"
then
    logerror "❌ could not read the Kerberos settings of $container"
    exit 1
fi
if [[ -n "$verbose" ]]
then
    log "🐞 plan: $(jq -c . "$tmp_dir/plan.json")"
fi

results="$tmp_dir/results.txt"
: > "$results"
nb_entries=$(jq '.entries | length' "$tmp_dir/plan.json")
if [[ "$nb_entries" -gt 0 ]]
then
    log "🔐 checking Kerberos from $container (sidecar container with the MIT Kerberos tools)"
    krb5_path=$(jq -r '.krb5_conf' "$tmp_dir/plan.json")
    docker cp "$container:$krb5_path" "$tmp_dir/kc/krb5.conf" > /dev/null 2>&1 || true
    entries=""
    for i in $(seq 0 $((nb_entries - 1)))
    do
        p=$(jq -r ".entries[$i].principal" "$tmp_dir/plan.json")
        k=$(jq -r ".entries[$i].keytab" "$tmp_dir/plan.json")
        side=""
        if [[ -n "$k" ]]
        then
            side="/kc/keytab-$i"
            docker cp -L "$container:$k" "$tmp_dir/kc/keytab-$i" > /dev/null 2>&1 || : > "$tmp_dir/kc/keytab-$i"
        fi
        entries+="$i|$p|$side"$'\n'
    done
    # keytabs of the local brokers (KafkaServer section, or listener.name.*.gssapi.sasl.jaas.config)
    for broker in broker broker2 broker3 broker4
    do
        [[ -d "$tmp_dir/$broker" ]] || continue
        bk=$(python3 -I "$tool_dir/kerberos_check.py" plan --dir "$tmp_dir/$broker" 2>/dev/null | jq -r '[.entries[] | select(.scopes | map(test("KafkaServer|listener.name")) | any) | .keytab][0] // empty')
        if [[ -n "$bk" ]]
        then
            docker cp -L "$broker:$bk" "$tmp_dir/kc/brokers/$broker.keytab" > /dev/null 2>&1 || true
        fi
    done

    # clock of the container against the KDC container (or this machine): Kerberos allows 5 minutes
    c_epoch=$(docker exec "$container" date +%s 2>/dev/null || echo "")
    ref_name="this machine"
    ref_epoch=$(date +%s)
    if [[ "$container" != "kdc" ]] && is_container_running kdc
    then
        ref_name="the kdc container"
        ref_epoch=$(docker exec kdc date +%s 2>/dev/null || date +%s)
    fi
    if [[ -n "$c_epoch" ]]
    then
        skew=$((c_epoch - ref_epoch))
        abs=${skew#-}
        if [[ $abs -gt 300 ]]
        then
            echo "RESULT|global|fail|clock|$container is ${skew}s away from $ref_name: above the 5 minutes Kerberos allows: the JVM gets Clock skew too great (the kinit below runs on the real time of the sidecar)|sync the clocks (NTP); a clock shifted with playground debug clock: --reset" >> "$results"
        elif [[ $abs -gt 60 ]]
        then
            echo "RESULT|global|warn|clock|$container is ${skew}s away from $ref_name|sync the clocks (NTP)" >> "$results"
        else
            echo "RESULT|global|ok|clock|$container is ${skew}s away from $ref_name|" >> "$results"
        fi
    fi

    service=$(jq -r '.service' "$tmp_dir/plan.json")
    hosts=$(jq -r '.hosts | join(" ")' "$tmp_dir/plan.json")
    # shellcheck disable=SC2016
    if ! docker run --rm --network "container:$container" \
        -v "$tmp_dir/kc:/kc:ro" -v "$tool_dir/check.sh:/check.sh:ro" \
        -e "KC_KRB5=/kc/krb5.conf" -e "KC_ENTRIES=$entries" -e "KC_SERVICE=$service" -e "KC_HOSTS=$hosts" \
        --entrypoint sh $PLAYGROUND_NETSHOOT_IMAGE -c 'apk add -q krb5 > /dev/null 2>&1 || { echo "RESULT|global|fail|tools|could not install the MIT Kerberos tools in the sidecar (apk add krb5): no internet access?|"; exit 0; }; bash /check.sh' >> "$results" 2> "$tmp_dir/sidecar.err"
    then
        logerror "❌ the check container failed: $(tail -1 "$tmp_dir/sidecar.err")"
        exit 1
    fi
fi

set +e
if [[ -n "$output_json" ]]
then
    python3 -I "$tool_dir/kerberos_check.py" render --plan "$tmp_dir/plan.json" --results "$results" --json >&3
else
    python3 -I "$tool_dir/kerberos_check.py" render --plan "$tmp_dir/plan.json" --results "$results"
fi
ret=$?
set -e
exit $ret

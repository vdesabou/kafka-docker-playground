json="${args[--json]}"
fail_on_error="${args[--fail-on-error]}"

# --json: the log lines and the nested commands write to stderr, only the JSON object goes to stdout (fd 3)
if [[ -n "$json" ]]
then
    exec 3>&1 1>&2
fi

status_tmp=$(mktemp -d)
trap 'rm -rf "$status_tmp"' EXIT

# what goes wrong ("what|next command"), and what is worth knowing without being an error
problems=()
notices=()

if container_engine_is_podman
then
    engine="podman"
    log "🦭 Container engine: podman"
else
    engine="docker"
    log "🐳 Container engine: docker"
fi

test_file=$(playground state get run.test_file)

# a clone (or worktree) where no example ran yet has no run.test_file in playground.ini
if [ -n "$test_file" ] && [ ! -f "$test_file" ]
then
    logerror "File $test_file retrieved from $root_folder/playground.ini does not exist!"
    exit 1
fi

connector_type=$(playground state get run.connector_type)

# without the redirection, the background job keeps the stdout of 'playground status' open: a pipe reading it
# ('playground status | grep …', an agent, the Alfred workflow) would wait for the job to end
playground generate-fzf-find-files > /dev/null 2>&1 &

get_environment_used

#
# 1. is something running for this checkout? run.test_file is only the last example started, it is still there after
#    'playground stop' or when another session removed the containers
#
running=0
own_containers=""
if [[ "$environment" == cfk* ]]
then
    if kubectl -n confluent get pods --no-headers 2> /dev/null | grep -q .
    then
        running=1
    fi
else
    own_containers=$(get_running_containers_of_this_checkout)
    if [ -n "$own_containers" ]
    then
        running=1
    fi
fi

#
# 2. the example, the environment, the versions and the flags of its run
#
example=""
run_date=""
run_result=""
run_flags=""
if [ -n "$test_file" ]
then
    example=$(basename "$(dirname "$(dirname "$test_file")")")/$(basename "$(dirname "$test_file")")/$(basename "$test_file")
    # its last run in the history: 'playground run -f <file> --tag 8.3.0 # date=2026-12-15T10:08:04 … result=FAILURE …'
    history_file="$root_folder/playground-run-history"
    if [ -f "$history_file" ]
    then
        history_line=$(grep -F -- "-f $test_file" "$history_file" | grep -F " # date=" | tail -1)
        if [ -n "$history_line" ]
        then
            meta=" ${history_line##* # }"
            run_date=$(echo "$meta" | sed -n 's/.* date=\([^ ]*\).*/\1/p')
            run_date="${run_date/T/ }"
            run_result=$(echo "$meta" | sed -n 's/.* result=\([^ ]*\).*/\1/p')
            run_flags="${history_line%% # *}"
            run_flags="${run_flags#*-f $test_file}"
            run_flags=$(echo "$run_flags" | sed -e 's/^ *//' -e 's/ *$//')
        fi
    fi
    last_run="${run_date:+ (started $run_date${run_result:+, $run_result})}"
    if [ $running -eq 1 ]
    then
        log "🚀 Running example"
        echo "$example"
    elif [[ "$environment" == "ccloud" ]]
    then
        # a fully managed example runs no container: its connectors, if any are left, are listed below
        log "🌤️ Last example started"
        echo "$example$last_run"
    else
        log "💤 Nothing is running, last example started"
        echo "$example$last_run"
    fi
else
    logwarn "🤷 no example was started from $root_folder yet (no run.test_file in playground.ini)"
fi

# the versions really running (the image of the broker), not the default of the checkout
cp_version=""
connect_version=""
if [ $running -eq 1 ]
then
    if [[ "$environment" == cfk* ]]
    then
        cp_version=$(kubectl -n confluent get pod kafka-0 -o jsonpath='{.spec.containers[0].image}' 2> /dev/null | sed -n 's/.*:\([^:]*\)$/\1/p')
    else
        if echo "$own_containers" | grep -qx "broker"
        then
            cp_version=$(docker inspect -f '{{.Config.Image}}' broker 2> /dev/null | sed -n 's/.*:\([^:]*\)$/\1/p')
        fi
        if echo "$own_containers" | grep -qx "connect"
        then
            connect_version=$(docker inspect -f '{{.Config.Image}}' connect 2> /dev/null | sed -n 's/.*:\([^:]*\)$/\1/p')
        fi
    fi
fi
if [ -n "$environment" ]
then
    header="🧭 environment $environment"
    [ -n "$cp_version" ] && header="$header · CP $cp_version"
    [ -n "$connect_version" ] && [ "$connect_version" != "$cp_version" ] && header="$header · connect $connect_version"
    [ -n "$run_flags" ] && header="$header · flags: $run_flags"
    log "$header"
fi
if [ -n "$test_file" ]
then
    playground open-docs --only-show-url
fi

#
# 3. the containers: health, and whose they are (several sessions share one docker daemon)
#
log "🐳 Containers"
containers_json='[]'
other_folders=""
if [[ "$environment" == cfk* ]]
then
    if [ $running -eq 1 ]
    then
        kubectl -n confluent get pods
        containers_json=$(kubectl -n confluent get pods -o json 2> /dev/null | jq -c '[.items[] | {name: .metadata.name, state: (.status.phase // "Unknown"), status: ([.status.containerStatuses[]?.ready] | if length > 0 and all then "ready" else "not ready" end), image: (.spec.containers[0].image // null), other_checkout: null}]' 2> /dev/null || echo '[]')
        not_ready=$(echo "$containers_json" | jq -r '.[] | select(.state != "Succeeded" and (.state != "Running" or .status != "ready")) | .name' | tr '\n' ' ' | sed 's/ *$//')
        if [ -n "$not_ready" ]
        then
            logwarn "💀 some pods are not ready: $not_ready"
            problems+=("pods not ready: $not_ready|kubectl -n confluent describe pod <pod>")
        fi
    else
        log "💤 no pod in namespace confluent"
    fi
else
    if [ -z "$(docker ps -aq --filter "label=com.docker.compose.project" 2> /dev/null)" ]
    then
        log "💤 no container"
    else
        docker ps -a --filter "label=com.docker.compose.project" --format "table {{.Names}}\t{{.Status}}\t{{.Image}}"
        # whose container: the working_dir label of docker compose (an exited container too, so that the crash of
        # another session's container is not reported as ours); no label: counted as ours
        checkout_root=$(cd "$root_folder" 2> /dev/null && pwd -P)
        containers_json=$(docker ps -a --filter "label=com.docker.compose.project" --format '{{.Names}}|{{.State}}|{{.Status}}|{{.Image}}|{{.Label "com.docker.compose.project.working_dir"}}' | jq -R -s -c --arg root "$checkout_root" '
            split("\n") | map(select(length > 0) | split("|") | (.[4] | if . == "" then null else . end) as $dir
            | {name: .[0], state: .[1], status: .[2], image: .[3], working_dir: $dir,
               other_checkout: ($dir != null and $root != "" and (($dir + "/") | startswith($root + "/") | not))})')
        other_folders=$(echo "$containers_json" | jq -r '.[] | select(.other_checkout) | .working_dir' | sed -e 's|/environment/[^/]*$||' -e 's|/ccloud/environment$||' | sort -u)
        # the containers of this checkout that are down (the ones of another checkout are not ours to judge)
        unhealthy=$(echo "$containers_json" | jq -r '.[] | select(.other_checkout | not) | select((.state | IN("exited", "restarting", "dead")) or (.status | test("unhealthy"))) | "\(.name) (\(.status))"')
        if [[ -n "$unhealthy" ]]
        then
            logwarn "💀 some containers are not running or not healthy, check them with 'playground container logs --container <container> --errors':"
            echo "$unhealthy"
            first_down=$(echo "$unhealthy" | head -1 | awk '{ print $1 }')
            problems+=("$(echo "$unhealthy" | wc -l | tr -d ' ') container(s) down: $(echo "$unhealthy" | awk '{ print $1 }' | tr '\n' ' ' | sed 's/ *$//')|playground container logs --container $first_down --errors")
        fi
        if [[ -n "$other_folders" ]]
        then
            logwarn "🤝 containers started by another checkout, not this one (leave them alone):"
            echo "$other_folders"
            notices+=("containers of another checkout: $(echo "$other_folders" | tr '\n' ' ' | sed 's/ *$//')")
        fi
    fi
fi

#
# 4. the web UIs that run, with their url on this machine
#
urls_json='[]'
if [ $running -eq 1 ] && [[ "$environment" != cfk* ]]
then
    # container|port in the container|name
    ui_list="control-center|9021|Control Center
grafana|3000|Grafana (admin/password)
conduktor-console|8080|Conduktor
jobmanager|18081|Flink
zazkia|9191|tcp-proxy (Zazkia)
pyroscope|4040|Pyroscope"
    ports=$(docker ps --format '{{.Names}}|{{.Ports}}' 2> /dev/null)
    url_lines=""
    while IFS='|' read -r ui_container ui_port ui_name
    do
        echo "$own_containers" | grep -qx "$ui_container" || continue
        host_port=$(echo "$ports" | awk -F'|' -v c="$ui_container" -v p="$ui_port" '$1 == c {
            n = split($2, mappings, ", ")
            for (i = 1; i <= n; i++) if (mappings[i] ~ "->" p "/tcp$" && mappings[i] ~ /^0\.0\.0\.0:/) { sub(/^0\.0\.0\.0:/, "", mappings[i]); sub(/->.*/, "", mappings[i]); print mappings[i]; exit }
        }')
        [ -n "$host_port" ] || continue
        url_lines="$url_lines$ui_name|http://localhost:$host_port"$'\n'
    done <<< "$ui_list"
    if [ -n "$url_lines" ]
    then
        log "🌐 Web UIs"
        echo -n "$url_lines" | awk -F'|' '{ printf "%-26s %s\n", $1, $2 }'
        urls_json=$(echo -n "$url_lines" | jq -R -s -c 'split("\n") | map(select(length > 0) | split("|") | {name: .[0], url: .[1]})')
    fi
fi

#
# 5. the connectors (listed once, then every command gets the list) and the topics, per cluster
#
connectors_json='[]'
topics_json='[]'
if [ $running -eq 1 ] || [[ "$environment" == "ccloud" ]]
then
    # mdc-* environments: the connectors and topics of each cluster, unless one is selected with PLAYGROUND_CLUSTER
    clusters="current"
    if [[ "$environment" == mdc* ]] && [[ -z "$PLAYGROUND_CLUSTER" ]] && [[ -z "$(playground state get run.cluster)" ]]
    then
        clusters="us europe"
    fi
    for cluster in $clusters
    do
        cluster_field="null"
        if [[ "$cluster" != "current" ]]
        then
            log "🌍 Cluster $cluster"
            export PLAYGROUND_CLUSTER="$cluster"
            cluster_field="\"$cluster\""
        fi
        # the connect worker of a local environment: none (a broker-only example), or down (already a problem above)
        connect_container=""
        if [ "$connector_type" != "$CONNECTOR_TYPE_FULLY_MANAGED" ] && [ "$connector_type" != "$CONNECTOR_TYPE_CUSTOM" ] && [[ "$environment" != cfk* ]]
        then
            connect_container="connect"
            [[ "$cluster" != "current" ]] && connect_container="connect-$cluster"
        fi
        if [ -n "$connect_container" ] && ! echo "$containers_json" | jq -e --arg c "$connect_container" 'any(.[]; .name == $c and (.other_checkout | not))' > /dev/null
        then
            log "🧩 no $connect_container container in this environment: no connector to show"
            connectors=""
            rc=-1
        elif [ -n "$connect_container" ] && ! echo "$own_containers" | grep -qx "$connect_container"
        then
            log "🧩 $connect_container is not running: no connector to show"
            connectors=""
            rc=-1
        else
            connectors=$(PG_LOG_TO_STDERR=1 playground get-connector-list 2> "$status_tmp/list.log") && rc=0 || rc=$?
        fi
        if [ $rc -eq -1 ]
        then
            :
        elif [ $rc -ne 0 ]
        then
            list_error=$(sed -e 's/\x1b\[[0-9;]*m//g' -E -e 's/^[0-9]{2}:[0-9]{2}:[0-9]{2} [^ ]+ (❌ )?//' "$status_tmp/list.log" | grep -v "^ *$" | tail -1)
            if [ -n "$connect_container" ]
            then
                logwarn "🧩 the REST API of $connect_container does not answer${list_error:+: $list_error}"
                problems+=("the REST API of $connect_container does not answer|playground container logs --container $connect_container --errors")
            else
                logwarn "🧩 could not list the $connector_type connectors${list_error:+: $list_error}"
                problems+=("could not list the $connector_type connectors|playground connector status")
            fi
        elif [ -z "$connectors" ]
        then
            log "💤 No $connector_type connector is running"
        else
            # the table goes to the terminal, the JSON gives the states, the traces and the plugin versions
            playground connector status --json --connector "$connectors" > "$status_tmp/status.json" 2> "$status_tmp/status.log" || true
            grep -v "applying command to all connectors" "$status_tmp/status.log" || true
            statuses=$(cat "$status_tmp/status.json")
            echo "$statuses" | jq -e 'type == "array"' > /dev/null 2>&1 || statuses='[]'

            # the lag of the sinks, in one call (sources come back with an error: left out)
            lags=$(playground connector show-lag --json --connector "$connectors" 2> /dev/null) || true
            echo "$lags" | jq -e 'type == "array"' > /dev/null 2>&1 || lags='[]'
            lag_lines=$(echo "$lags" | jq -r '.[] | select(.total_lag != null) | "\(.connector)|\(.total_lag)"')
            if [ -n "$lag_lines" ]
            then
                log "🐢 Consumer lag of the sink connectors"
                echo "$lag_lines" | awk -F'|' '{ printf "%-30s %s%s\n", $1, $2, ($2 == 0 ? " ✅" : " records behind") }'
            fi

            if [ -z "$json" ]
            then
                if [ "$connector_type" == "$CONNECTOR_TYPE_ONPREM" ] || [ "$connector_type" == "$CONNECTOR_TYPE_SELF_MANAGED" ]
                then
                    playground connector versions | grep -v "applying command to all connectors" || true
                    playground connector open-docs --only-show-url
                fi
                playground connector show-config --connector "$connectors" | grep -v "applying command to all connectors" || true
                playground connector show-config-parameters --only-show-file-path --connector "$connectors" | grep -v "applying command to all connectors" || true
            fi

            cluster_connectors=$(echo "$statuses" | jq -c --argjson lags "$lags" --argjson cluster "$cluster_field" 'map(. as $s | . + {cluster: $cluster, lag: ($lags | map(select(.connector == $s.name)) | first | if . == null then null else .total_lag end)})')
            connectors_json=$(jq -c -n --argjson a "$connectors_json" --argjson b "$cluster_connectors" '$a + $b')
            while IFS= read -r failed
            do
                [ -n "$failed" ] || continue
                problems+=("connector $failed is $(echo "$statuses" | jq -r --arg n "$failed" '.[] | select(.name == $n) | if .state != "RUNNING" then .state else "RUNNING with a FAILED task" end')|playground connector diagnose --connector $failed")
            done <<< "$(echo "$statuses" | jq -r '.[] | select(.healthy | not) | .name')"
        fi

        topics=$(PG_LOG_TO_STDERR=1 playground get-topic-list --skip-internal-topics 2> /dev/null) || true
        if [ -z "$topics" ]
        then
            log "🔘 No topic (internal topics are excluded)"
        else
            log "🔘 List of topics (internal topics are excluded)"
            echo "$topics" | tr ' ' '\n' | sed '/^$/d'
            cluster_topics=$(echo "$topics" | tr ' ' '\n' | sed '/^$/d' | jq -R -s -c --argjson cluster "$cluster_field" 'split("\n") | map(select(length > 0) | {name: ., cluster: $cluster})')
            topics_json=$(jq -c -n --argjson a "$topics_json" --argjson b "$cluster_topics" '$a + $b')
        fi
    done
    if [[ "$clusters" != "current" ]]
    then
        unset PLAYGROUND_CLUSTER
    fi
fi

#
# 6. faults still injected: the next run fails mysteriously when one is forgotten
#
fault_lines=""
if [ $running -eq 1 ] && [[ "$environment" != cfk* ]]
then
    # debug clock: libfaketime in the container, its offset in the staging folder of the host
    for c in $own_containers
    do
        if docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$c" 2> /dev/null | grep -q "^LD_PRELOAD=/tmp/faketime/libfaketime"
        then
            offset=$(cat "/tmp/playground-faketime/$c/faketime.rc" 2> /dev/null)
            if [ -n "$offset" ] && [ "$offset" != "+0" ]
            then
                fault_lines="$fault_lines$c|🕰️ debug clock: fake time ($offset)|playground debug clock --container $c --reset"$'\n'
            fi
        fi
    done
    # debug dns: a proxy sidecar per container, its rules in /rules
    for c in $(docker ps --filter "label=playground.debug-dns.container" --format '{{.Label "playground.debug-dns.container"}}' 2> /dev/null)
    do
        rules=$(docker exec "playground-debug-dns-$c" cat /rules 2> /dev/null | awk 'NF { printf "%s%s %s%s", sep, $1, $2, ($3 != "" ? " " $3 : ""); sep = ", " }')
        if [ -n "$rules" ]
        then
            fault_lines="$fault_lines$c|🔤 debug dns: $rules|playground debug dns --container $c --reset"$'\n'
        fi
    done
    # debug degrade-traffic / block-traffic: their records
    faults=$(list_container_faults)
    if [ -n "$faults" ]
    then
        fault_lines="$fault_lines$faults"$'\n'
    fi
    # tcp-proxy: the zazkia container sits between a client and a service
    if echo "$own_containers" | grep -qx "zazkia"
    then
        route=$(jq -r '.[0] | "\(."service-hostname"):\(."service-port")"' /tmp/zazkia/zazkia-routes.json 2> /dev/null)
        fault_lines="${fault_lines}zazkia|🧲 tcp-proxy between the client and ${route:-a service} (delays, breaks, closes connections on demand)|playground tcp-proxy open-ui"$'\n'
    fi
fi
faults_json='[]'
if [ -n "$fault_lines" ]
then
    logwarn "🧨 Faults still injected"
    echo -n "$fault_lines" | awk -F'|' '{ printf "%-20s %s\n   ↩️  %s\n", $1, $2, $3 }'
    faults_json=$(echo -n "$fault_lines" | jq -R -s -c 'split("\n") | map(select(length > 0) | split("|") | {container: .[0], fault: .[1], remove_with: .[2]})')
    notices+=("$(echo -n "$fault_lines" | grep -c .) fault(s) still injected")
fi

#
# 7. background producers (topic produce --background) still sending
#
producers_json='[]'
producer_lines=""
background_dir="/tmp/playground-topic-produce"
for info in "$background_dir"/*.info
do
    [ -f "$info" ] || continue
    id=$(basename "$info" .info)
    pid=$(cat "$background_dir/$id.pid" 2> /dev/null)
    if [[ -n "$pid" ]] && kill -0 "$pid" 2> /dev/null && [ ! -f "$background_dir/$id.rc" ]
    then
        topic=$(sed -n 's/^topic=//p' "$info" | head -1)
        rate=$(sed -n 's/^rate=//p' "$info" | head -1)
        started=$(sed -n 's/^started=//p' "$info" | head -1)
        sent=$(cat "$background_dir/$id.progress" 2> /dev/null)
        producer_lines="$producer_lines$topic|${sent:-0}|${rate:-no limit}|$started|$background_dir/$id.log"$'\n'
    fi
done
if [ -n "$producer_lines" ]
then
    log "🌙 Background producers still running (stop with: playground topic produce --topic <topic> --stop)"
    echo -n "$producer_lines" | awk -F'|' '{ printf "%-30s %s records sent, rate %s/s, since %s\n", $1, $2, $3, $4 }'
    producers_json=$(echo -n "$producer_lines" | jq -R -s -c 'split("\n") | map(select(length > 0) | split("|") | {topic: .[0], records_sent: (.[1] | tonumber? // 0), rate: .[2], started: .[3], log: .[4]})')
    notices+=("$(echo -n "$producer_lines" | grep -c .) background producer(s) running")
fi

if [[ "$environment" == "ccloud" ]] && [ -z "$json" ]
then
    display_ccloud_leftovers
    display_ccloud_hints || true
fi

ec2_list=$(playground state get "ec2.running_list")
if [ -z "$json" ]
then
    check_for_ec2_instance_running
fi
if [ -n "$ec2_list" ]
then
    notices+=("ec2 instance(s) running: $(echo "$ec2_list" | tr '|' ' ')")
fi

#
# 8. the verdict: one line, and the next command when something is wrong
#
nb_containers=$(echo "$containers_json" | jq '[.[] | select(.other_checkout != true)] | length')
nb_up=$(echo "$containers_json" | jq '[.[] | select(.other_checkout != true) | select(.state == "running" or .state == "Running" or .state == "Succeeded")] | length')
nb_connectors=$(echo "$connectors_json" | jq 'length')
nb_connectors_running=$(echo "$connectors_json" | jq '[.[] | select(.state == "RUNNING" and .healthy)] | length')
summary=""
[ -n "$environment" ] && summary="$environment"
[ -n "$example" ] && summary="$summary · $example"
if [ $running -eq 1 ]
then
    [ "$nb_containers" -gt 0 ] && summary="$summary · $nb_up/$nb_containers containers up"
    summary="$summary · $nb_connectors_running/$nb_connectors connector(s) RUNNING"
    [ -n "$cp_version" ] && summary="$summary · CP $cp_version"
elif [[ "$environment" == "ccloud" ]]
then
    summary="$summary · $nb_connectors_running/$nb_connectors connector(s) RUNNING"
fi
summary="${summary# · }"

echo ""
if [ ${#problems[@]} -gt 0 ]
then
    verdict="error"
    for problem in "${problems[@]}"
    do
        logerror "❌ ${problem%%|*}: ${problem#*|}"
    done
elif [ $running -eq 0 ] && [[ "$environment" != "ccloud" ]]
then
    verdict="idle"
    log "💤 nothing is running for this checkout${summary:+ (last: $summary)}"
else
    verdict="ok"
    log "✅ $summary"
fi
for notice in "${notices[@]}"
do
    logwarn "👀 $notice"
done

if [[ -n "$json" ]]
then
    printf '%s\n' "${problems[@]}" | jq -R -s -c 'split("\n") | map(select(length > 0) | {problem: (split("|")[0]), next_step: (split("|")[1:] | join("|"))})' > "$status_tmp/problems.json"
    printf '%s\n' "${notices[@]}" | jq -R -s -c 'split("\n") | map(select(length > 0))' > "$status_tmp/notices.json"
    jq -n \
        --arg verdict "$verdict" \
        --arg engine "$engine" \
        --arg environment "$environment" \
        --arg example "$example" \
        --arg test_file "$test_file" \
        --argjson running "$( [ $running -eq 1 ] && echo true || echo false )" \
        --arg started "$run_date" \
        --arg result "$run_result" \
        --arg flags "$run_flags" \
        --arg cp_version "$cp_version" \
        --arg connect_version "$connect_version" \
        --arg connector_type "$connector_type" \
        --arg other_folders "$other_folders" \
        --arg ec2 "$ec2_list" \
        --argjson containers "$containers_json" \
        --argjson urls "$urls_json" \
        --argjson connectors "$connectors_json" \
        --argjson topics "$topics_json" \
        --argjson faults "$faults_json" \
        --argjson producers "$producers_json" \
        --slurpfile problems "$status_tmp/problems.json" \
        --slurpfile notices "$status_tmp/notices.json" '
        def nullable: if . == "" then null else . end;
        {
            verdict: $verdict,
            problems: $problems[0],
            notices: $notices[0],
            container_engine: $engine,
            environment: ($environment | nullable),
            example: {
                file: ($test_file | nullable),
                name: ($example | nullable),
                running: $running,
                last_run: {started: ($started | nullable), result: ($result | nullable), flags: ($flags | nullable)}
            },
            versions: {cp: ($cp_version | nullable), connect: ($connect_version | nullable)},
            connector_type: ($connector_type | nullable),
            containers: $containers,
            other_checkouts: ($other_folders | split("\n") | map(select(length > 0))),
            web_uis: $urls,
            connectors: $connectors,
            topics: $topics,
            faults: $faults,
            background_producers: $producers,
            ec2_instances_running: ($ec2 | split("|") | map(select(length > 0)))
        }' >&3
fi

if [[ -n "$fail_on_error" ]] && [ "$verdict" == "error" ]
then
    exit 1
fi

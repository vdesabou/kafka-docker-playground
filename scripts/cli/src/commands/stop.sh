environment=$(playground state get run.environment)
test_file=$(playground state get run.test_file)
cfk_port_forward_pids=$(ps -axo pid=,command= | grep -E '[k]ubectl( |.* )port-forward ' | grep 'confluent' | awk '{print $1}')

docker_command=$(playground state get run.docker_command)
# 🤖 agent mode: with no environment recorded here (a fresh worktree), the CFK port-forwards running on the machine
# belong to another checkout (another session's CFK cluster): leave them alone
if [ -z "$environment" ] && [ -n "$cfk_port_forward_pids" ] && is_agent_session && [ -z "${PLAYGROUND_ALLOW_OTHER_SESSION_STOP:-}" ]
then
    logwarn "🤖 agent session: not stopping the CFK port-forward process(es) $(echo "$cfk_port_forward_pids" | tr '\n' ' ' | sed 's/ *$//'): no environment is recorded in $root_folder/playground.ini, they belong to another checkout"
    cfk_port_forward_pids=""
fi
# the values of 'container set-environment-variables' belong to the containers that are about to go
clear_env_overrides
if [ -z "$test_file" ] && [ -z "$docker_command" ] && [ -z "$cfk_port_forward_pids" ]
then
    log "💤 no example was started with 'playground run', nothing to stop"
    exit 0
fi
if [ -n "$test_file" ] && [ ! -f "$test_file" ]
then
    # deleted repro model, removed worktree…: the containers still run, stop them with the saved docker compose command
    logwarn "⚠️ file $test_file retrieved from $root_folder/playground.ini does not exist anymore, stopping with the docker compose command saved there"
fi
export flink_connectors=""
filename=$(basename -- "$test_file")
test_file_directory="$(dirname "${test_file}")"

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
if [ -z "$PG_VERBOSE_MODE" ]
then
    trap 'rm -rf $tmp_dir' EXIT
else
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi

log "🛑 Stopping example $filename in dir $test_file_directory"

if [[ "$environment" == cfk* ]] || [[ -z "$environment" && -n "$cfk_port_forward_pids" ]]
then
    cfk_stop_script="$root_folder/environment/cfk/stop.sh"
    if [ -f "$cfk_stop_script" ]
    then
        bash "$cfk_stop_script"
    fi

    if [[ -n "$cfk_port_forward_pids" ]]
    then
        log "🔀 Stopping CFK port-forward process(es): $(echo "$cfk_port_forward_pids" | tr '\n' ' ' | sed 's/ *$//')"
        echo "$cfk_port_forward_pids" | xargs kill > /dev/null 2>&1 || true
    else
        log "🔀 No CFK port-forward process found"
    fi
    exit 0
fi

if [[ "$environment" == "ccloud" ]] && [ -z "$PG_SKIP_CCLOUD_RUN_CLEANUP" ]
then
    maybe_cleanup_ccloud_run_resources
fi

# the DNS proxies of 'playground debug dns' share the network namespace of a container of the example: not part of
# the docker compose project, removed first
debug_dns_proxies=$(docker ps -aq --filter label=playground.debug-dns.container 2> /dev/null)
if [ -n "$debug_dns_proxies" ]
then
    log "🔤 removing the DNS proxies of playground debug dns"
    docker rm -f $debug_dns_proxies > /dev/null 2>&1 || true
fi

# the background producers of 'playground topic produce --background' started from this folder
for info in /tmp/playground-topic-produce/*.info
do
    [ -f "$info" ] || continue
    [ "$(sed -n 's/^root_folder=//p' "$info" | head -1)" == "$root_folder" ] || continue
    background_id=$(basename "$info" .info)
    background_pid=$(cat "/tmp/playground-topic-produce/$background_id.pid" 2> /dev/null)
    if [[ -n "$background_pid" ]] && kill -0 "$background_pid" 2> /dev/null
    then
        log "🌙 stopping background producer $background_id (pid $background_pid)"
        kill_tree "$background_pid"
    fi
    rm -f /tmp/playground-topic-produce/$background_id.{info,pid,progress,stop,rc}
done

# the timers of 'playground debug block-traffic --duration' started from this folder (the rules go with the containers)
for info in /tmp/playground-block-traffic/*.info
do
    [ -f "$info" ] || continue
    [ "$(sed -n 's/^root_folder=//p' "$info" | head -1)" == "$root_folder" ] || continue
    timer_pid=$(sed -n 's/^pid=//p' "$info" | head -1)
    if [[ -n "$timer_pid" ]] && kill -0 "$timer_pid" 2> /dev/null
    then
        log "⏳ stopping the timer of playground debug block-traffic --duration (pid $timer_pid)"
        kill_tree "$timer_pid"
    fi
    rm -f "$info" "${info%.info}.log"
done

# the compose project is named after the folder of the first -f file: environment/plaintext/docker-compose.yml for every
# environment, so every checkout (main checkout, worktrees, clones) uses the same project "plaintext". 'docker compose
# down' removes all the containers of the project, also those another checkout started: remove only ours then
first_compose_file=$(echo "$docker_command" | grep -oE -- '-f [^ ]+' | head -1 | cut -c4-)
if [ -n "$first_compose_file" ]
then
    compose_project=$(basename "$(dirname "$first_compose_file")" | tr '[:upper:]' '[:lower:]')
    others=$(get_containers_of_other_checkouts "$compose_project")
    if [ -n "$others" ]
    then
        logwarn "⚠️ containers of docker compose project $compose_project were started by another checkout: not running 'docker compose down', it would remove them too:"
        echo "$others" | head -20 | sed 's/^/     /'
        own=$(get_containers_of_this_checkout "$compose_project")
        if [ -n "$own" ]
        then
            log "🛑 removing the containers of this checkout only: $(echo "$own" | tr '\n' ' ' | sed 's/ *$//')"
            docker rm -f -v $own > /dev/null 2>&1 || true
        fi
        exit 0
    fi
fi

echo "$docker_command" > $tmp_dir/tmp

sed -e "s|up -d|down -v --remove-orphans|g" \
    $tmp_dir/tmp > $tmp_dir/tmp2

sed -e "s|--quiet-pull||g" \
    $tmp_dir/tmp2 > $tmp_dir/playground-command-stop

# the command sources utils.sh: with CONNECTOR_TAG/ZIP/JAR set, it looks for the docker-compose override of this
# temporary script, does not find one and exits before 'docker compose down' (a stop installs no connector anyway)
if ! env -u CONNECTOR_TAG -u CONNECTOR_ZIP -u CONNECTOR_JAR bash $tmp_dir/playground-command-stop
then
    logerror "❌ could not stop the example with the docker compose command saved in $root_folder/playground.ini"
    logerror "👉 to remove every container instead: playground container kill-all"
    exit 1
fi
name="${args[--name]}"
wait_for="${args[--wait-for]}"
max_wait="${args[--max-wait]}"
json="${args[--json]}"
verbose="${args[--verbose]}"

get_environment_used

if [[ -n "$wait_for" ]] && [[ -z "$name" ]]
then
    logerror "❌ --wait-for needs --name: the name of the alert (label alertname)"
    exit 1
fi

# Alertmanager listens on 9093: the alertmanager-c3-v2 container, or a container of the Control Center pod with cfk
if [[ "$environment" == cfk* ]]
then
    target="controlcenter-0"
else
    target="alertmanager-c3-v2"
    if ! docker ps --format '{{.Names}}' | grep -qx "$target"
    then
        logerror "❌ container $target is not running: Control Center (next-gen) is not part of the environment (playground run --enable-control-center)"
        exit 1
    fi
fi

# the active alerts as a JSON array (the JSON line only: the helper can log before it)
function active_alerts_json () {
    run_in_network_namespace "$target" "curl -s 'http://localhost:9093/api/v2/alerts?active=true'" 2>/dev/null | grep -E '^\[' | tail -1
}

# name, state, start and summary of the active alerts (of --name when set), one line per alert, tab separated
function alert_rows () {
    echo "$1" | jq -r --arg n "$name" '.[]? | select($n == "" or .labels.alertname == $n) | [.labels.alertname, .status.state, .startsAt, (.annotations.summary // "")] | @tsv' 2>/dev/null
}

function print_alerts () {
    local alerts_json="$1" rows
    if [[ -n "$json" ]]
    then
        echo "$alerts_json" | jq --arg n "$name" '[.[]? | select($n == "" or .labels.alertname == $n) | {name: .labels.alertname, state: .status.state, starts_at: .startsAt, summary: (.annotations.summary // null), labels: .labels}]'
        return
    fi
    rows=$(alert_rows "$alerts_json")
    if [[ -z "$rows" ]]
    then
        log "🔕 no active alert${name:+ named $name} in Alertmanager"
        return
    fi
    { printf 'NAME\tSTATE\tSTARTS AT\tSUMMARY\n'; echo "$rows"; } | column -t -s $'\t'
}

alerts_json=$(active_alerts_json)
if [[ -z "$alerts_json" ]]
then
    logerror "❌ no answer from Alertmanager on $target:9093 (/api/v2/alerts)"
    exit 1
fi

if [[ -z "$wait_for" ]]
then
    print_alerts "$alerts_json"
    exit 0
fi

log "⏳ Waiting up to $max_wait seconds for alert $name to be $wait_for in Alertmanager"
cur_wait=0
while true
do
    rows=$(alert_rows "$alerts_json")
    if { [[ "$wait_for" == "active" ]] && [[ -n "$rows" ]]; } || { [[ "$wait_for" == "resolved" ]] && [[ -z "$rows" ]]; }
    then
        log "✅ alert $name is $wait_for"
        [[ "$wait_for" == "active" ]] && print_alerts "$alerts_json"
        exit 0
    fi
    if [ $cur_wait -ge $max_wait ]
    then
        logerror "❌ alert $name is not $wait_for after $max_wait seconds"
        print_alerts "$alerts_json"
        logerror "   is the rule loaded by Prometheus, and does Prometheus send its alerts to Alertmanager? (CONFIG_PATH=/mnt/config on prometheus-c3-v2 and alertmanager-c3-v2, environment/plaintext/docker-compose.yml)"
        exit 1
    fi
    sleep 5
    cur_wait=$((cur_wait+5))
    alerts_json=$(active_alerts_json)
done

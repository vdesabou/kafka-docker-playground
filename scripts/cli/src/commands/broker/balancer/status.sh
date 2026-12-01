wait_for_status="${args[--wait-for-status]}"
max_wait="${args[--max-wait]}"
verbose="${args[--verbose]}"

# "Balancer status: ENABLED" and the lines after it, without the log4j / SLF4J noise
function balancer_output () {
    run_kafka_admin_tool kafka-rebalance-cluster "$@" 2>&1 | grep -v -E "^$|SLF4J|log4j|^\[[0-9-]+ [0-9:,]+\] (WARN|INFO)"
}

function balancer_status () {
    echo "$1" | grep -m1 -o -E "Balancer status: [A-Z_]+" | awk '{print $3}'
}

if [[ -n "$wait_for_status" ]]
then
    wait_for_status=$(echo "$wait_for_status" | tr '[:lower:]' '[:upper:]')
    log "⏳ Waiting up to $max_wait seconds for the balancer status $wait_for_status"
    cur_wait=0
    while true
    do
        output=$(balancer_output --status)
        current=$(balancer_status "$output")
        if [ "$current" == "$wait_for_status" ]
        then
            break
        fi
        if [ $cur_wait -ge $max_wait ]
        then
            echo "$output"
            logerror "❌ the balancer status is still ${current:-unknown} after $max_wait seconds, expected $wait_for_status"
            if [ "$current" == "" ] || [ "$current" == "DISABLED" ]
            then
                logerror "   Self-Balancing needs confluent.balancer.enable=true on the brokers and the controllers"
            fi
            exit 1
        fi
        sleep 10
        cur_wait=$((cur_wait+10))
    done
fi

log "⚖️ Status of the balancer"
output=$(balancer_output --status)
echo "$output"
if [ -z "$(balancer_status "$output")" ]
then
    logerror "❌ could not get the status of the balancer"
    exit 1
fi
log "⚖️ Uneven load balance status (kafka-rebalance-cluster --describe)"
balancer_output --describe || true

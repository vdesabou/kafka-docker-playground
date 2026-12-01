broker="${args[--broker]}"
status_only="${args[--status]}"
no_wait="${args[--no-wait]}"
max_wait="${args[--max-wait]}"
verbose="${args[--verbose]}"

# kafka-remove-brokers output without the log4j / SLF4J noise
function remove_brokers () {
    run_kafka_admin_tool kafka-remove-brokers --broker-id "$broker" "$@" 2>&1 | grep -v -E "^$|SLF4J|log4j|^\[[0-9-]+ [0-9:,]+\] (WARN|INFO)"
}

if [[ -n "$status_only" ]]
then
    log "🔎 Status of the removal of broker $broker"
    remove_brokers --describe
    exit 0
fi

log "🧹 Removing broker $broker: Self-Balancing moves its replicas to the other brokers, then shuts it down"
cur_wait=0
while true
do
    output=$(remove_brokers --delete)
    if echo "$output" | grep -q -E "Started remove broker task|remove broker task.{0,40}(already|in progress)"
    then
        echo "$output"
        break
    fi
    # right after the start, Self-Balancing has not collected enough metrics (up to 30 minutes according to the docs)
    if echo "$output" | grep -q -i -E "insufficient|not enough|metrics|not yet|initializ|starting|BalancerOfflineException|retriable"
    then
        if [ $cur_wait -ge $max_wait ]
        then
            echo "$output"
            logerror "❌ Self-Balancing still refuses the removal of broker $broker after $max_wait seconds"
            exit 1
        fi
        log "⏳ Self-Balancing is not ready yet ($(echo "$output" | grep -i -m1 -E "error|exception|insufficient|not enough" | cut -c 1-200)), retrying in 30 seconds"
        sleep 30
        cur_wait=$((cur_wait+30))
        continue
    fi
    echo "$output"
    logerror "❌ the removal of broker $broker was refused"
    if echo "$output" | grep -q -i "only replica\|replication factor"
    then
        logerror "   a partition has its only replica on broker $broker: Self-Balancing can't move it (raise the replication factor first)"
    fi
    exit 1
done

if [[ -n "$no_wait" ]]
then
    log "🎓 follow it with: playground broker remove --broker $broker --status"
    exit 0
fi

log "⏳ Waiting up to $max_wait seconds for the removal of broker $broker to end"
cur_wait=0
while true
do
    output=$(remove_brokers --describe)
    if echo "$output" | grep -q -E "removal status - SUCCESS|removal status: SUCCESS"
    then
        echo "$output"
        log "✅ broker $broker removed"
        exit 0
    fi
    if echo "$output" | grep -q -E "removal status - (FAILED|ERROR|CANCELED)|removal status: (FAILED|ERROR|CANCELED)"
    then
        echo "$output"
        logerror "❌ the removal of broker $broker failed"
        exit 1
    fi
    if [ $cur_wait -ge $max_wait ]
    then
        echo "$output"
        logerror "❌ the removal of broker $broker did not end after $max_wait seconds"
        exit 1
    fi
    sleep 15
    cur_wait=$((cur_wait+15))
done

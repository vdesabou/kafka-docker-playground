topic="${args[--topic]}"
link="${args[--link]}"
wait_for_state="${args[--wait-for-state]}"
max_wait="${args[--max-wait]}"
verbose="${args[--verbose]}"

describe_args=(--describe)
[[ -n "$topic" ]] && describe_args+=(--topics "$topic")
[[ -n "$link" ]] && describe_args+=(--links "$link")

if [[ -n "$wait_for_state" ]]
then
    if [[ -z "$topic" ]]
    then
        logerror "❌ --wait-for-state requires --topic"
        exit 1
    fi
    log "⏳ Waiting up to $max_wait seconds for mirror topic(s) $topic to be $wait_for_state"
    cur_wait=0
    while true
    do
        output=$(run_kafka_admin_tool kafka-mirrors "${describe_args[@]}" 2>/dev/null || true)
        # one "State: <state>" per partition: all of them must be in the expected state
        states=$(echo "$output" | grep -o -E "State: [A-Z_]+" | awk '{print $2}' | sort -u)
        if [[ -n "$states" ]] && [[ "$states" == "$wait_for_state" ]]
        then
            log "✅ mirror topic(s) $topic: $wait_for_state"
            echo "$output" | grep -v "^$"
            exit 0
        fi
        if [ $cur_wait -ge $max_wait ]
        then
            logerror "❌ mirror topic(s) $topic not $wait_for_state after $max_wait seconds (states: $(echo $states))"
            echo "$output" | grep -v "^$"
            exit 1
        fi
        sleep 5
        cur_wait=$((cur_wait+5))
    done
fi

log "🔬 Describing mirror topics${topic:+ $topic}"
run_cluster_link_tool kafka-mirrors "${describe_args[@]}" || exit 1

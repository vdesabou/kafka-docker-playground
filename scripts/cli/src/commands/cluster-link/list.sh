link="${args[--link]}"
include_topics="${args[--include-topics]}"
wait_for_state="${args[--wait-for-state]}"
max_wait="${args[--max-wait]}"
verbose="${args[--verbose]}"

list_args=(--list)
[[ -n "$link" ]] && list_args+=(--link "$link")
[[ -n "$include_topics" ]] && list_args+=(--include-topics)

if [[ -n "$wait_for_state" ]]
then
    if [[ -z "$link" ]]
    then
        logerror "❌ --wait-for-state requires --link"
        exit 1
    fi
    log "⏳ Waiting up to $max_wait seconds for cluster link $link to be $wait_for_state"
    cur_wait=0
    while true
    do
        line=$(run_kafka_admin_tool kafka-cluster-links --list --link "$link" 2>/dev/null | grep "Link name: '$link'" || true)
        if echo "$line" | grep -q -i -E "(state|status)[^,]*'?$wait_for_state'?"
        then
            log "✅ cluster link $link is $wait_for_state"
            echo "$line"
            exit 0
        fi
        if [ $cur_wait -ge $max_wait ]
        then
            logerror "❌ cluster link $link is not $wait_for_state after $max_wait seconds"
            if [[ -n "$line" ]]
            then
                echo "$line"
            else
                logerror "   no cluster link $link on this cluster (playground cluster-link list)"
            fi
            exit 1
        fi
        sleep 5
        cur_wait=$((cur_wait+5))
    done
fi

log "🔗 Listing cluster links"
run_cluster_link_tool kafka-cluster-links "${list_args[@]}" || exit 1

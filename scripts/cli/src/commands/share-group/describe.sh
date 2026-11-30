group="${args[--group]}"
members="${args[--members]}"
state="${args[--state]}"
wait_for_members="${args[--wait-for-members]}"
max_wait="${args[--max-wait]}"
verbose="${args[--verbose]}"

# kafka-share-groups exits 0 on errors such as an unknown group, detect them from the output
function describe_share_group() {
    set +e
    output=$(run_kafka_admin_tool kafka-share-groups --describe --group "$group" "$@" 2>&1)
    set -e
    error=$(echo "$output" | grep -m1 "^Error: " || true)
    if [ -n "$error" ]
    then
        return 1
    fi
    return 0
}

if [[ -n "$wait_for_members" ]]
then
    if [[ -z "$group" ]]
    then
        logerror "❌ --wait-for-members requires --group"
        exit 1
    fi
    log "⏳ Waiting up to $max_wait seconds for $wait_for_members members in share group $group"
    cur_wait=0
    while true
    do
        nb=0
        if describe_share_group --members
        then
            nb=$(echo "$output" | awk -v g="$group" '$1 == g' | wc -l | tr -d ' ')
        fi
        if [ "$nb" -ge "$wait_for_members" ]
        then
            log "✅ share group $group has $nb members"
            echo "$output" | grep -v "^$"
            exit 0
        fi
        if [ $cur_wait -ge $max_wait ]
        then
            logerror "❌ share group $group has $nb members after $max_wait seconds, expected $wait_for_members"
            exit 1
        fi
        sleep 2
        cur_wait=$((cur_wait+2))
    done
fi

if [[ ! -n "$group" ]]
then
    log "✨ --group flag was not provided, applying command to all share groups"
    group=$(playground get-share-group-list)
    if [ "$group" == "" ]
    then
        logerror "❌ No share group found !"
        exit 1
    fi
fi

items=($group)
for group in "${items[@]}"
do
    log "🔬 Describing share group $group"
    describe_args=()
    [[ -n "$state" ]] && describe_args+=(--state)
    [[ -n "$members" ]] && describe_args+=(--members)
    if ! describe_share_group "${describe_args[@]}"
    then
        logerror "❌ Failed to describe share group $group: $(echo "$output" | grep -m1 "^Error: " | sed 's/^Error: //')"
        exit 1
    fi
    echo "$output" | grep -v "^$"
    if [[ -z "$state" ]] && [[ -z "$members" ]]
    then
        # LAG is the 5th column
        total_lag=$(echo "$output" | awk '$1 != "GROUP" && $5 ~ /^[0-9]+$/ {sum += $5; found = 1} END {if (found) print sum}')
        if [ -n "$total_lag" ]
        then
            if [ "$total_lag" == "0" ]
            then
                log "🏁 Total lag for share group $group: 0"
            else
                log "🐢 Total lag for share group $group: $total_lag"
            fi
        fi
    fi
done

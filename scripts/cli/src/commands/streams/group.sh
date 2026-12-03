application_id="${args[--application-id]}"
verbose_members="${args[--verbose-members]}"
wait_for_members="${args[--wait-for-members]}"
max_wait="${args[--max-wait]}"
verbose="${args[--verbose]}"

if [[ -n "$wait_for_members" ]]
then
    log "⏳ Waiting until streams group $application_id has $wait_for_members member(s) (up to $max_wait seconds)"
    start=$SECONDS
    while true
    do
        # GROUP COORDINATOR (ID) ASSIGNOR STATE #MEMBERS
        nb=$(run_kafka_admin_tool kafka-streams-groups --describe --group "$application_id" --state 2>/dev/null < /dev/null | awk -v g="$application_id" '$1 == g {print $NF; exit}')
        if [ "$nb" == "$wait_for_members" ]
        then
            log "✅ streams group $application_id has $nb member(s), after $((SECONDS - start)) seconds"
            break
        fi
        if [ $((SECONDS - start)) -ge "$max_wait" ]
        then
            logerror "❌ streams group $application_id has ${nb:-no} member(s) after $max_wait seconds, expected $wait_for_members"
            exit 1
        fi
        sleep 3
    done
fi

set +e
state_output=$(run_kafka_admin_tool kafka-streams-groups --describe --group "$application_id" --state 2>&1 < /dev/null)
rc=$?
set -e
if [ $rc -ne 0 ] || ! echo "$state_output" | grep -q "^$application_id "
then
    if echo "$state_output" | grep -q -E "is not a streams group|GroupIdNotFound|does not exist"
    then
        logerror "❌ $application_id is not a streams group: the application uses group.protocol=classic (the default), see playground consumer-group describe --group $application_id, or it never joined"
    elif echo "$state_output" | grep -q -E "not a recognized option|Could not find or load main class|command not found"
    then
        logerror "❌ kafka-streams-groups is not available in this version: the streams rebalance protocol (KIP-1071) needs CP 8.2 or later"
    else
        logerror "❌ kafka-streams-groups --describe failed:"
        echo "$state_output" | grep -v -E "^WARNING|^[[:space:]]+at " | head -10
    fi
    exit 1
fi

log "👥 Streams group $application_id (group.protocol=streams, KIP-1071)"
echo "$state_output" | grep -v -E "^WARNING|^$"
echo ""

members_args=(--describe --group "$application_id" --members)
[[ -n "$verbose_members" ]] && members_args+=(--verbose)
log "🧑‍🤝‍🧑 Members and their tasks (ACTIVE / STANDBY / WARMUP: <subtopology>:[<partitions>])"
run_kafka_admin_tool kafka-streams-groups "${members_args[@]}" 2>&1 < /dev/null | grep -v -E "^WARNING|^$"
echo ""

log "📏 Lag of the input and repartition topics"
run_kafka_admin_tool kafka-streams-groups --describe --group "$application_id" 2>&1 < /dev/null | grep -v -E "^WARNING|^$" | { read -r header; echo "$header"; sort -k2,2 -k3,3n; }

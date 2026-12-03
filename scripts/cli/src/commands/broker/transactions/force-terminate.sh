transactional_id="${args[--transactional-id]}"
verbose="${args[--verbose]}"

# kafka-transactions force-terminate does not check the transactional id: an unknown one is created (state Empty)
state=$(run_kafka_admin_subcommand_tool kafka-transactions describe --transactional-id "$transactional_id" 2>/dev/null | sed -n '/^CoordinatorId/,$p' | head -2 | awk -F'\t' '
    { for (f = 1; f <= NF; f++) gsub(/^[ ]+|[ ]+$/, "", $f) }
    NR == 1 { for (i = 1; i <= NF; i++) if ($i == "TransactionState") col = i }
    NR == 2 && col { print $col }')
if [[ ! -n "$state" ]]
then
    logerror "❌ transactional id $transactional_id not found (playground broker transactions list): force-terminate would create it"
    exit 1
fi
if [ "$state" != "Ongoing" ]
then
    logwarn "💱 transactional id $transactional_id is $state, not Ongoing: there is no transaction to abort, its producer epoch is bumped anyway"
fi

log "💣 Force terminating the ongoing transaction of $transactional_id ($state)"
rc=0
output=$(run_kafka_admin_subcommand_tool kafka-transactions force-terminate --transactional-id "$transactional_id" 2>&1) || rc=$?
output=$(echo "$output" | grep -v -E "^$|SLF4J|log4j|^WARNING|^[[:space:]]+at " || true)
if [ $rc -ne 0 ] || echo "$output" | grep -q -E "^Error|Exception"
then
    logerror "❌ kafka-transactions force-terminate failed:"
    echo "$output"
    if echo "$output" | grep -q -E "invalid choice|unrecognized arguments"
    then
        logerror "   this version of kafka-transactions has no force-terminate (KIP-939): use playground broker transactions abort"
    fi
    exit 1
fi
[[ -n "$output" ]] && echo "$output"
log "✅ transaction of $transactional_id force terminated: aborted, and its producer fenced (epoch bumped)"
playground broker transactions describe --transactional-id "$transactional_id"

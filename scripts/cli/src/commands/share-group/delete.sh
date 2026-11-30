group="${args[--group]}"
topic="${args[--topic]}"
verbose="${args[--verbose]}"

if [[ -n "$topic" ]]
then
    log "🧹 Deleting offsets of share group $group for topic $topic"
    delete_args=(--delete-offsets --group "$group" --topic "$topic")
else
    log "🗑️ Deleting share group $group"
    delete_args=(--delete --group "$group")
fi

output=$(run_kafka_admin_tool kafka-share-groups "${delete_args[@]}" 2>&1) || true

# kafka-share-groups exits 0 on errors such as an unknown or non-empty group, detect them from the output
error=$(echo "$output" | grep -m1 -E "^Error: |GroupNotEmptyException|GroupIdNotFoundException|does not exist|is not empty|failed" || true)
if [ -n "$error" ]
then
    logerror "❌ Failed to delete: ${error#Error: }"
    echo "$output" | grep -v "^$" | grep -vF "$error" | grep -v -E "^[[:space:]]+at " || true
    if echo "$output" | grep -qE "NonEmpty|not empty|GroupNotEmpty"
    then
        logerror "   the group still has active members: stop its share consumers first (playground share-group describe --group $group --members)"
    fi
    exit 1
fi
echo "$output" | grep -v "^$"
log "✅ Done"

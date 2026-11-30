group="${args[--group]}"
topic="${args[--topic]}"
to_earliest="${args[--to-earliest]}"
to_latest="${args[--to-latest]}"
to_datetime="${args[--to-datetime]}"
dry_run="${args[--dry-run]}"
verbose="${args[--verbose]}"

reset_args=()
nb_specs=0
[[ -n "$to_earliest" ]] && { reset_args+=(--to-earliest); nb_specs=$((nb_specs+1)); description="to earliest"; }
[[ -n "$to_latest" ]] && { reset_args+=(--to-latest); nb_specs=$((nb_specs+1)); description="to latest"; }
[[ -n "$to_datetime" ]] && { reset_args+=(--to-datetime "$to_datetime"); nb_specs=$((nb_specs+1)); description="to datetime $to_datetime"; }
if [ $nb_specs -ne 1 ]
then
    logerror "❌ set exactly one of --to-earliest, --to-latest, --to-datetime"
    exit 1
fi

if [[ -n "$topic" ]]
then
    reset_args+=(--topic "$topic")
    scope="topic $topic"
else
    reset_args+=(--all-topics)
    scope="all its topics"
fi

if [[ -n "$dry_run" ]]
then
    reset_args+=(--dry-run)
    log "🧪 Dry run: start offset of share group $group on $scope $description"
else
    reset_args+=(--execute)
    log "⏪ Resetting start offset of share group $group on $scope $description"
fi

output=$(run_kafka_admin_tool kafka-share-groups --reset-offsets --group "$group" "${reset_args[@]}" 2>&1) || true

# kafka-share-groups exits 0 on errors such as an active group, detect them from the output
error=$(echo "$output" | grep -m1 -E "^Error: |inactive|does not exist|not empty" || true)
if [ -n "$error" ]
then
    logerror "❌ Failed to reset offsets of share group $group: ${error#Error: }"
    if echo "$output" | grep -qE "inactive|not empty"
    then
        logerror "   the group must have no active member: stop its share consumers first (playground share-group describe --group $group --members)"
    fi
    exit 1
fi
echo "$output" | grep -v "^$"
if [[ -n "$dry_run" ]]
then
    log "🧪 Nothing was changed, run again without --dry-run to apply"
else
    log "✅ Start offset of share group $group reset"
fi

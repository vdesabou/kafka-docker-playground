application_id="${args[--application-id]}"
verbose="${args[--verbose]}"
eval "set_configs=(${args[--set]:-})"
eval "delete_configs=(${args[--delete]:-})"

if [ ${#set_configs[@]} -gt 0 ] || [ ${#delete_configs[@]} -gt 0 ]
then
    alter_args=(--entity-type groups --entity-name "$application_id" --alter)
    if [ ${#set_configs[@]} -gt 0 ]
    then
        for config in "${set_configs[@]}"
        do
            if [[ "$config" != *=* ]]
            then
                logerror "❌ --set $config: expected key=value"
                exit 1
            fi
        done
        alter_args+=(--add-config "$(IFS=, ; echo "${set_configs[*]}")")
    fi
    if [ ${#delete_configs[@]} -gt 0 ]
    then
        alter_args+=(--delete-config "$(IFS=, ; echo "${delete_configs[*]}")")
    fi
    log "⚙️ Changing the configs of group $application_id: ${set_configs[*]} ${delete_configs[*]:+(deleted: ${delete_configs[*]})}"
    set +e
    output=$(run_kafka_admin_tool kafka-configs "${alter_args[@]}" 2>&1 < /dev/null)
    rc=$?
    set -e
    if [ $rc -ne 0 ] || echo "$output" | grep -q -E "^Error|Exception"
    then
        logerror "❌ kafka-configs --alter failed:"
        echo "$output" | grep -v -E "^WARNING|^[[:space:]]+at " | head -10
        exit 1
    fi
    log "✅ configs of group $application_id changed: the next assignment of the group uses them"
fi

log "⚙️ Configs of group $application_id"
run_kafka_admin_tool kafka-configs --entity-type groups --entity-name "$application_id" --describe 2>&1 < /dev/null | grep -v -E "^WARNING|^$"

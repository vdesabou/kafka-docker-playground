group="${args[--group]}"
verbose="${args[--verbose]}"
eval "configs=(${args[--config]})"

for config in "${configs[@]}"
do
    if [[ "$config" != *=* ]]
    then
        logerror "❌ --config $config: expected key=value"
        exit 1
    fi
done

joined=$(IFS=, ; echo "${configs[*]}")
log "⚙️ Setting $joined on share group $group"
run_quota_kafka_configs $'--entity-type\tgroups\t--entity-name\t'"$group" --alter --add-config "$joined" || exit 1
playground share-group config get --group "$group"

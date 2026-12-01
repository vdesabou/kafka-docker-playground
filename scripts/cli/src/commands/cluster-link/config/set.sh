link="${args[--link]}"
config_file="${args[--config-file]}"
verbose="${args[--verbose]}"
eval "configs=(${args[--config]})"

if [ ${#configs[@]} -eq 0 ] && [[ -z "$config_file" ]]
then
    logerror "❌ set --config key=value or --config-file"
    exit 1
fi

alter_args=(--alter --cluster-link "$link")
if [ ${#configs[@]} -gt 0 ]
then
    joined=$(join_cluster_link_configs "${configs[@]}") || exit 1
    alter_args+=(--add-config "$joined")
fi
if [[ -n "$config_file" ]]
then
    remote="/tmp/playground-cluster-link-$link-alter.properties"
    copy_file_to_admin_tool_container "$config_file" "$remote" || exit 1
    alter_args+=(--add-config-file "$remote")
fi

log "⚙️ Setting configs on cluster link $link"
run_cluster_link_tool kafka-configs "${alter_args[@]}" || exit 1
playground cluster-link config get --link "$link"

link="${args[--link]}"
config_file="${args[--config-file]}"
cluster_id="${args[--cluster-id]}"
source_cluster="${args[--source-cluster]}"
consumer_group_filters="${args[--consumer-group-filters-json-file]}"
topic_filters="${args[--topic-filters-json-file]}"
acl_filters="${args[--acl-filters-json-file]}"
verbose="${args[--verbose]}"
eval "configs=(${args[--config]})"

create_args=(--create --link "$link")

if [ ${#configs[@]} -gt 0 ]
then
    joined=$(join_cluster_link_configs "${configs[@]}") || exit 1
    create_args+=(--config "$joined")
fi

if [[ -n "$config_file" ]]
then
    remote="/tmp/playground-cluster-link-$link.properties"
    copy_file_to_admin_tool_container "$config_file" "$remote" || exit 1
    create_args+=(--config-file "$remote")
fi

if [[ -n "$source_cluster" ]]
then
    cluster_id=$(get_cluster_id_of "$source_cluster")
    if [[ -z "$cluster_id" ]]
    then
        logerror "❌ could not find the cluster id of cluster $source_cluster: is it running? (playground broker describe --cluster $source_cluster)"
        exit 1
    fi
    log "🆔 cluster id of $source_cluster: $cluster_id"
fi
[[ -n "$cluster_id" ]] && create_args+=(--cluster-id "$cluster_id")

for pair in "consumer-group-filters-json:$consumer_group_filters" "topic-filters-json:$topic_filters" "acl-filters-json:$acl_filters"
do
    option="${pair%%:*}"
    file="${pair#*:}"
    [[ -z "$file" ]] && continue
    if ! json=$(jq -c . "$file" 2>/dev/null) || [[ -z "$json" ]]
    then
        logerror "❌ $file is not valid JSON"
        exit 1
    fi
    create_args+=("--$option" "$json")
done

log "🔗 Creating cluster link $link"
run_cluster_link_tool kafka-cluster-links "${create_args[@]}" || exit 1
log "✅ Cluster link $link created"

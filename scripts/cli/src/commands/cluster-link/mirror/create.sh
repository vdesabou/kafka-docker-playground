link="${args[--link]}"
mirror_topic="${args[--mirror-topic]}"
source_topic="${args[--source-topic]}"
replication_factor="${args[--replication-factor]}"
verbose="${args[--verbose]}"

create_args=(--create --mirror-topic "$mirror_topic" --link "$link")
[[ -n "$source_topic" ]] && create_args+=(--source-topic "$source_topic")
[[ -n "$replication_factor" ]] && create_args+=(--replication-factor "$replication_factor")

if [[ -n "$source_topic" ]]
then
    log "🪞 Creating mirror topic $mirror_topic of source topic $source_topic on cluster link $link"
else
    log "🪞 Creating mirror topic $mirror_topic on cluster link $link"
fi
if ! run_cluster_link_tool kafka-mirrors "${create_args[@]}"
then
    if [[ -z "$source_topic" ]]
    then
        logerror "   with a cluster.link.prefix, the mirror topic name starts with the prefix and --source-topic is required (playground cluster-link config get --link $link)"
    fi
    exit 1
fi
log "✅ Mirror topic $mirror_topic created"

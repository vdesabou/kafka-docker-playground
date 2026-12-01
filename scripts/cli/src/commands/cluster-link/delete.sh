link="${args[--link]}"
force="${args[--force]}"
verbose="${args[--verbose]}"

delete_args=(--delete --link "$link")
[[ -n "$force" ]] && delete_args+=(--force)

log "🗑️ Deleting cluster link $link"
if ! run_cluster_link_tool kafka-cluster-links "${delete_args[@]}"
then
    if [[ -z "$force" ]]
    then
        logerror "   a link with mirror topics is refused: promote, fail over or delete them first (playground cluster-link mirror list --link $link), or use --force"
    fi
    exit 1
fi
log "✅ Cluster link $link deleted"

cluster_name="${args[--cluster-name]}"
verbose="${args[--verbose]}"

log "🗑️ Unregistering cluster $cluster_name from the cluster registry"
mds_request DELETE "/security/1.0/registry/clusters/$cluster_name" || exit 1
log "✅ cluster $cluster_name unregistered"

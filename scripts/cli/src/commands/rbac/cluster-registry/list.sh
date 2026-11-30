cluster_name="${args[--cluster-name]}"
json="${args[--json]}"
verbose="${args[--verbose]}"

mds_request GET /security/1.0/registry/clusters || exit 1

# an array of {clusterName, scope: {clusters: {kafka-cluster, connect-cluster…}}, hosts: [{host, port}], protocol}
clusters=$(jq -c 'if type == "array" then . else (.clusters // []) end' <<< "$mds_output" 2> /dev/null)
if [[ -z "$clusters" ]]
then
  logerror "❌ unexpected answer of MDS to GET /security/1.0/registry/clusters: $mds_output"
  exit 1
fi
if [[ -n "$cluster_name" ]]
then
  clusters=$(jq -c --arg n "$cluster_name" 'map(select(.clusterName == $n))' <<< "$clusters")
fi

if [[ -n "$json" ]]
then
  jq . <<< "$clusters"
else
  if [ "$(jq 'length' <<< "$clusters")" != "0" ]
  then
    {
      printf "NAME\tTYPE\tKAFKA ID\tCOMPONENT ID\tHOSTS\tPROTOCOL\n"
      jq -r '.[] | (.scope.clusters // {}) as $c
        | ([$c | keys[] | select(. != "kafka-cluster")] | first // "kafka-cluster") as $type
        | [.clusterName, $type, ($c["kafka-cluster"] // "-"), (if $type == "kafka-cluster" then "-" else ($c[$type] // "-") end),
           ([(.hosts // [])[] | "\(.host):\(.port)"] | join(",") | if . == "" then "-" else . end), (.protocol // "-")] | @tsv' <<< "$clusters"
    } | column -t -s $'\t'
  fi
fi

if [ "$(jq 'length' <<< "$clusters")" == "0" ]
then
  if [[ -n "$cluster_name" ]]
  then
    logerror "❌ cluster $cluster_name is not in the cluster registry"
    exit 1
  fi
  logwarn "the cluster registry is empty"
fi

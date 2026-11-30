cluster_name="${args[--cluster-name]}"
type="${args[--type]}"
hosts="${args[--hosts]}"
protocol="${args[--protocol]}"
verbose="${args[--verbose]}"

# docs: English letters, digits, underscores and dashes only
if [[ ! "$cluster_name" =~ ^[A-Za-z0-9_-]+$ ]]
then
  logerror "❌ cluster name $cluster_name: only English letters, digits, _ and - are allowed"
  exit 1
fi

if [[ -z "$hosts" ]]
then
  case "$type" in
    kafka) hosts="broker:10091" ;;
    schema-registry) hosts="schema-registry:8081" ;;
    connect) hosts="connect:8083" ;;
    ksqldb) hosts="ksqldb-server:8088" ;;
  esac
fi
if [[ -z "$protocol" ]]
then
  if [ "$type" == "kafka" ]
  then
    protocol="SASL_PLAINTEXT"
  else
    protocol="HTTP"
  fi
fi

hosts_json="[]"
IFS=',' read -r -a host_array <<< "$hosts"
for h in "${host_array[@]}"
do
  if [[ ! "$h" =~ ^[^:]+:[0-9]+$ ]]
  then
    logerror "❌ host $h should be host:port"
    exit 1
  fi
  hosts_json=$(jq -c --arg host "${h%:*}" --argjson port "${h##*:}" '. + [{host: $host, port: $port}]' <<< "$hosts_json")
done

get_mds_scope "$type" || exit 1
body=$(jq -nc --arg name "$cluster_name" --argjson scope "$mds_scope" --argjson hosts "$hosts_json" --arg protocol "$protocol" \
  '[{clusterName: $name, scope: $scope, hosts: $hosts, protocol: $protocol}]')

log "🏷️ Registering $type cluster $cluster_name ($hosts, $protocol) in the cluster registry"
mds_request POST /security/1.0/registry/clusters "$body" || exit 1
playground rbac cluster-registry list --cluster-name "$cluster_name"

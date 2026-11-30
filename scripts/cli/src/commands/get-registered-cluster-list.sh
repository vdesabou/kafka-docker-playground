set +e
mds_request GET /security/1.0/registry/clusters > /dev/null 2>&1 && jq -r 'if type == "array" then . else (.clusters // []) end | .[].clusterName' <<< "$mds_output" 2> /dev/null | sort
set -e

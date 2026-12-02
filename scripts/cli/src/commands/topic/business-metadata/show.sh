topic="${args[--topic]}"
verbose="${args[--verbose]}"

get_catalog_topic_qualified_name "$topic" || exit 1
log "🔎 Business metadata of topic $topic ($qualified_name)"
if ! handle_catalog_rest_api GET "/catalog/v1/entity/type/kafka_topic/name/$qualified_name/businessmetadata"
then
    if [ "$http_code" == "404" ]
    then
        log "💤 No business metadata on topic $topic"
        exit 0
    fi
    exit 1
fi
if [ "$(echo "$curl_output" | jq '[.[]?] | length')" == "0" ]
then
    log "💤 No business metadata on topic $topic"
    exit 0
fi
printf "%-30s %-30s %-40s\n" "NAME" "ATTRIBUTE" "VALUE"
echo "$curl_output" | jq -r '.[]? | .typeName as $name | (.attributes // {}) | to_entries[] | [$name, .key, (.value | tostring)] | @tsv' | sort | while IFS=$'\t' read -r name attribute value
do
    printf "%-30s %-30s %-40s\n" "$name" "$attribute" "$value"
done

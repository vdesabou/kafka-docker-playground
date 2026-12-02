topic="${args[--topic]}"
field="${args[--field]}"
verbose="${args[--verbose]}"

get_catalog_tag_entity "$topic" "$field" || exit 1
log "🔎 Tags of $entity_label ($qualified_name)"
handle_catalog_rest_api GET "/catalog/v1/entity/type/$entity_type/name/$qualified_name/tags" || exit 1
if [ "$(echo "$curl_output" | jq 'length')" == "0" ]
then
    log "💤 No tag on $entity_label"
    exit 0
fi
echo "$curl_output" | jq -r '.[].typeName' | sort

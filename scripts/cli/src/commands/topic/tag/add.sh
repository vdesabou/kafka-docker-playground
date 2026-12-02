topic="${args[--topic]}"
tag="${args[--tag]}"
field="${args[--field]}"
verbose="${args[--verbose]}"

get_catalog_tag_entity "$topic" "$field" || exit 1
log "🏷️ Adding tag $tag to $entity_label ($qualified_name)"
body=$(jq -cn --arg type "$entity_type" --arg name "$qualified_name" --arg tag "$tag" '[{entityType: $type, entityName: $name, typeName: $tag}]')
handle_catalog_rest_api POST "/catalog/v1/entity/tags" "$body" || exit 1
error=$(echo "$curl_output" | jq -r '.[0].error // empty' 2>/dev/null || true)
if [ -n "$error" ]
then
    logerror "❌ Failed to add tag $tag to $entity_label: $error"
    if [ -n "$field" ]
    then
        logwarn "💡 the tag must apply to schema fields: 'playground topic tag create --tag $tag --entity-types kafka_topic,sr_field'"
    fi
    exit 1
fi
log "✅ Tag $tag added to $entity_label"

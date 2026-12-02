topic="${args[--topic]}"
tag="${args[--tag]}"
field="${args[--field]}"
verbose="${args[--verbose]}"

get_catalog_tag_entity "$topic" "$field" || exit 1
log "🧽 Removing tag $tag from $entity_label ($qualified_name)"
encoded_tag=$(jq -rn --arg tag "$tag" '$tag | @uri')
handle_catalog_rest_api DELETE "/catalog/v1/entity/type/$entity_type/name/$qualified_name/tags/$encoded_tag" || exit 1
log "✅ Tag $tag removed from $entity_label"

topic="${args[--topic]}"
name="${args[--name]}"
verbose="${args[--verbose]}"

get_catalog_topic_qualified_name "$topic" || exit 1
log "🧽 Removing business metadata $name from topic $topic ($qualified_name)"
encoded_name=$(jq -rn --arg name "$name" '$name | @uri')
handle_catalog_rest_api DELETE "/catalog/v1/entity/type/kafka_topic/name/$qualified_name/businessmetadata/$encoded_name" || exit 1
log "✅ Business metadata $name removed from topic $topic"

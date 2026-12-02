topic="${args[--topic]}"
name="${args[--name]}"
verbose="${args[--verbose]}"
eval "values=(${args[--value]})"

attributes_json="{}"
for value in "${values[@]}"
do
    if [[ ! "$value" =~ ^[A-Za-z][A-Za-z0-9_]*= ]]
    then
        logerror "❌ --value $value is not valid: use <attribute>=<value>"
        exit 1
    fi
    attributes_json=$(echo "$attributes_json" | jq -c --arg k "${value%%=*}" --arg v "${value#*=}" '. + {($k): $v}')
done

get_catalog_topic_qualified_name "$topic" || exit 1

# POST the first time, PUT to update values already set
method="POST"
if handle_catalog_rest_api GET "/catalog/v1/entity/type/kafka_topic/name/$qualified_name/businessmetadata" > /dev/null 2>&1 && echo "$curl_output" | jq -e --arg name "$name" 'any(.[]?; .typeName == $name)' > /dev/null 2>&1
then
    method="PUT"
fi

log "✍️ Setting business metadata $name on topic $topic ($qualified_name): $attributes_json"
body=$(jq -cn --arg entity "$qualified_name" --arg name "$name" --argjson attributes "$attributes_json" '[{entityType: "kafka_topic", entityName: $entity, typeName: $name, attributes: $attributes}]')
handle_catalog_rest_api $method "/catalog/v1/entity/businessmetadata" "$body" || exit 1
error=$(echo "$curl_output" | jq -r '.[0].error // empty' 2>/dev/null || true)
if [ -n "$error" ]
then
    logerror "❌ Failed to set business metadata $name on topic $topic: $error"
    exit 1
fi
log "✅ Business metadata $name set on topic $topic"

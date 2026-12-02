name="${args[--name]}"
description="${args[--description]}"
verbose="${args[--verbose]}"
eval "attributes=(${args[--attribute]})"

for item in "$name" "${attributes[@]}"
do
    if [[ ! "$item" =~ ^[A-Za-z][A-Za-z0-9_]*$ ]]
    then
        logerror "❌ $item is not valid: a business metadata or attribute name must start with a letter and contain only letters, digits and underscores"
        exit 1
    fi
done

log "🆕 Creating Stream Catalog business metadata $name (attributes: ${attributes[*]})"
# string attributes, optional (only optional ones can be added later), applicable to topics
body=$(printf '%s\n' "${attributes[@]}" | jq -R . | jq -cs --arg name "$name" --arg description "${description:-$name}" '[{name: $name, description: $description, attributeDefs: [.[] | {name: ., isOptional: "true", cardinality: "SINGLE", typeName: "string", options: {maxStrLength: 100, applicableEntityTypes: "[\"kafka_topic\"]"}}]}]')
handle_catalog_rest_api POST "/catalog/v1/types/businessmetadatadefs" "$body" || exit 1
error=$(echo "$curl_output" | jq -r '.[0].error // empty' 2>/dev/null || true)
if [ -n "$error" ]
then
    logerror "❌ Failed to create business metadata $name: $error"
    exit 1
fi
log "✅ Business metadata $name created, set it with 'playground topic business-metadata set --topic <topic> --name $name --value ${attributes[0]}=<value>'"

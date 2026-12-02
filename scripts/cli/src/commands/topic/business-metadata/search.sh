name="${args[--name]}"
attribute="${args[--attribute]}"
value="${args[--value]}"
verbose="${args[--verbose]}"

log "🔎 Topics whose $name.$attribute starts with $value"
encoded_attribute=$(jq -rn --arg a "$name.$attribute" '$a | @uri')
encoded_value=$(jq -rn --arg v "$value" '$v | @uri')
handle_catalog_rest_api GET "/catalog/v1/search/attribute?type=kafka_topic&attrName=$encoded_attribute&attrValuePrefix=$encoded_value&limit=500" || exit 1
# the response is a search result, or an array holding one
topics=$(echo "$curl_output" | jq -r '(if type == "array" then .[0] else . end) | .entities[]? | .attributes.qualifiedName' | sort)
if [ -z "$topics" ]
then
    log "💤 No topic has $name.$attribute starting with $value"
    exit 0
fi
printf "%-30s %-60s\n" "TOPIC" "QUALIFIED NAME"
for qualified_name in $topics
do
    printf "%-30s %-60s\n" "${qualified_name##*:}" "$qualified_name"
done

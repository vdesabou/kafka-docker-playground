name="${args[--name]}"
verbose="${args[--verbose]}"

log "❌ Deleting Stream Catalog business metadata $name"
encoded_name=$(jq -rn --arg name "$name" '$name | @uri')
if ! handle_catalog_rest_api DELETE "/catalog/v1/types/businessmetadatadefs/$encoded_name"
then
    if [ "$http_code" == "409" ]
    then
        logwarn "💡 the business metadata is still set on entities: remove it with 'playground topic business-metadata remove --topic <topic> --name $name', then wait a minute for the catalog to catch up"
    fi
    exit 1
fi
log "✅ Business metadata $name deleted"

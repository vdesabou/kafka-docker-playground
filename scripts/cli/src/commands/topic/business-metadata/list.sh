verbose="${args[--verbose]}"

log "📇 Listing Stream Catalog business metadata definitions"
handle_catalog_rest_api GET "/catalog/v1/types/businessmetadatadefs" || exit 1
if [ "$(echo "$curl_output" | jq 'length')" == "0" ]
then
    log "💤 No business metadata defined, create one with 'playground topic business-metadata create --name <name> --attribute <attribute>'"
    exit 0
fi
printf "%-30s %-50s %-40s\n" "NAME" "ATTRIBUTES" "DESCRIPTION"
echo "$curl_output" | jq -r '.[] | [.name, ([.attributeDefs[]?.name] | join(",")), (.description // "")] | @tsv' | sort | while IFS=$'\t' read -r name attributes description
do
    printf "%-30s %-50s %-40s\n" "$name" "$attributes" "$description"
done

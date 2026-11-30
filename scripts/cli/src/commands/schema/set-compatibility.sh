# errexit can be left on by a filter or a library function: the checks below handle the failures themselves
set +e
subject="${args[--subject]}"
global="${args[--global]}"
compatibility="${args[--compatibility]}"
compatibility_group="${args[--compatibility-group]}"
verbose="${args[--verbose]}"

if [[ -n "$subject" ]] && [[ -n "$global" ]]
then
    logerror "❌ --subject and --global are mutually exclusive"
    exit 1
fi
if [[ ! -n "$subject" ]] && [[ ! -n "$global" ]]
then
    logerror "❌ set --subject <subject>, or --global for the rule of the whole registry"
    exit 1
fi

get_sr_url_and_security

path="/config"
if [[ -n "$subject" ]]
then
    log "🛡️ Set compatibility for subject ${subject} to $compatibility"
    path="/config/$(urlencode "${subject}")"
else
    log "🌍 Set the global compatibility of the registry to $compatibility"
fi
body=$(jq -n -c --arg c "$compatibility" --arg g "$compatibility_group" '{compatibility: $c} + (if $g == "" then {} else {compatibilityGroup: $g} end)')
if [[ -n "$compatibility_group" ]]
then
    log "🧩 Compatibility group: only the schemas with the same value of metadata property $compatibility_group are checked"
fi
sr_request PUT "$path" "$body" || sr_exit_on_error
# PUT /config answers {"compatibility": …} (GET answers compatibilityLevel)
echo "$sr_response" | jq -r '.compatibility // .compatibilityLevel'
if [[ -n "$compatibility_group" ]]
then
    echo "$sr_response" | jq -r 'if .compatibilityGroup then "compatibilityGroup: \(.compatibilityGroup)" else empty end'
fi

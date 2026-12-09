subscription="${args[--subscription]}"
example="${args[--example]}"
example_rel=""
if [ -n "$example" ]
then
    example=$(cd "$(dirname "$example")" && pwd)/$(basename "$example")
    example_rel="${example#"$root_folder"/}"
fi

# with --example: 0 when the example uses the resource provider $1 (the az commands of its script)
function azure_example_uses_provider () {
    local re
    case "$1" in
        Microsoft.Storage) re='az (storage|functionapp)' ;;
        Microsoft.DocumentDB) re='az cosmosdb' ;;
        Microsoft.EventHub) re='az eventhubs' ;;
        Microsoft.ServiceBus) re='az servicebus' ;;
        Microsoft.Kusto) re='az kusto' ;;
        Microsoft.Search) re='az search' ;;
        Microsoft.Web) re='az functionapp' ;;
        Microsoft.OperationalInsights) re='az monitor log-analytics' ;;
        Microsoft.Insights) re='az (monitor|functionapp)' ;;
        Microsoft.Sql) re='az (sql|synapse)' ;;
        *) return 0 ;;
    esac
    grep -qE "$re" "$example"
}

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[0;33m'
NC='\033[0m'

for tool in jq openssl curl
do
    if ! command -v $tool > /dev/null 2>&1
    then
        logerror "❌ $tool is not installed"
        exit 1
    fi
done

azure_tmp_dir=$(mktemp -d -t playground-azure-check.XXXXXX)
trap 'rm -rf "$azure_tmp_dir"' EXIT

# same resolution as an example: exported variable, then the active secrets profile
profile="$(get_active_secret_profile)"
function azure_check_value () {
    secret_get "$1" "$profile" 2> /dev/null || true
}
client_id="$(azure_check_value AZ_CLIENT_ID)"
client_secret="$(azure_check_value AZ_CLIENT_SECRET)"
tenant="$(azure_check_value AZ_TENANT_ID)"
if [[ ! -n "$subscription" ]]
then
    subscription="$(azure_check_value AZURE_SUBSCRIPTION_NAME)"
fi

# 1. login: the stored service principal when there is one (what the examples use), else your own az login
if [ -n "$client_id" ] && [ -n "$client_secret" ] && [ -n "$tenant" ]
then
    who="the service principal"
    log "🔑 login of service principal $client_id in tenant $tenant (client credentials, like the examples)"
    # not in a $( ): azure_access_token must reach this shell
    if ! azure_sp_token "$tenant" "$client_id" "$client_secret" > "$azure_tmp_dir/token.out"
    then
        out=$(cat "$azure_tmp_dir/token.out")
        logerror "❌ Entra ID rejected the login: $(echo "$out" | jq -r '"\(.error) \(.error_description)"' 2> /dev/null || echo "$out")"
        cause=$(azure_explain_login_error "$out")
        if [ -n "$cause" ]
        then
            logerror "   $cause"
        elif ! echo "$out" | grep -q '{'
        then
            logerror "   login.microsoftonline.com is not reachable from this machine (proxy, firewall?)"
        fi
        logerror "   to use your own az login instead, with no stored secret: playground secrets delete AZ_CLIENT_SECRET, then az login"
        exit 1
    fi
else
    who="your account"
    # a connector that authenticates with the service principal itself (connection.user = AZ_CLIENT_ID…)
    if [ -n "$example" ] && grep -q '"\$AZ_CLIENT_SECRET"' "$example"
    then
        logerror "❌ $example_rel needs a service principal (AZ_CLIENT_ID, AZ_CLIENT_SECRET, AZ_TENANT_ID): its connector authenticates with it, your az login is not enough"
        logerror "👉 playground account azure setup"
        exit 1
    fi
    if [ -n "$client_id" ] || [ -n "$client_secret" ]
    then
        logwarn "⚠️ AZ_CLIENT_ID, AZ_CLIENT_SECRET and AZ_TENANT_ID are not all set: the examples ignore them and use your az login"
    fi
    if ! command -v az > /dev/null 2>&1
    then
        logerror "❌ no service principal stored and the az CLI is not installed: the examples need one or the other"
        logerror "👉 install az (brew install azure-cli) and run az login, or playground account azure setup"
        exit 1
    fi
    if ! az account show -o json > "$azure_tmp_dir/account.json" 2> /dev/null
    then
        logerror "❌ no service principal stored and az is not logged in"
        logerror "👉 az login (the examples reuse that session, no secret stored)"
        exit 1
    fi
    az_user=$(jq -r '.user.name' "$azure_tmp_dir/account.json")
    az_type=$(jq -r '.user.type' "$azure_tmp_dir/account.json")
    tenant=$(jq -r '.tenantId' "$azure_tmp_dir/account.json")
    if [ "$az_type" != "user" ]
    then
        logerror "❌ your az CLI is logged in as $az_type $az_user, but no AZ_CLIENT_SECRET is stored"
        logerror "   the examples only reuse an az session of a user: they would open the browser for az login"
        logerror "👉 az logout --username $az_user && az login"
        exit 1
    fi
    log "🔑 no service principal stored: checking the az login of $az_user in tenant $tenant (what the examples reuse)"
    if ! azure_cli_token > "$azure_tmp_dir/token.out"
    then
        out=$(cat "$azure_tmp_dir/token.out")
        logerror "❌ the az login session can't get a token: $(jq -r '.error_description' "$azure_tmp_dir/token.out" 2> /dev/null || echo "$out")"
        cause=$(azure_explain_login_error "$out")
        logerror "   ${cause:-run az login again}"
        # an expired session (sign-in frequency, MFA): offer to log in again, then check again
        answer=""
        if [[ -z "$cause" || "$cause" == *"run az login"* ]] && [ -t 0 ] && [ -z "$GITHUB_RUN_NUMBER" ] && ! is_agent_session
        then
            read -r -p "🔑 run az login --tenant $tenant now? [y/N] " answer < /dev/tty
        fi
        if [[ "$answer" != "y" && "$answer" != "Y" ]]
        then
            exit 1
        fi
        if ! az login --tenant "$tenant" -o none
        then
            logerror "❌ az login failed"
            exit 1
        fi
        if ! azure_cli_token > "$azure_tmp_dir/token.out"
        then
            logerror "❌ the az login session still can't get a token: $(jq -r '.error_description' "$azure_tmp_dir/token.out" 2> /dev/null || cat "$azure_tmp_dir/token.out")"
            exit 1
        fi
    fi
fi
oid=$(azure_jwt_claim "$azure_access_token" oid)
log "✅ login works (object id $oid)"

function azure_get () {
    curl -sS -m 30 -o "$azure_tmp_dir/out.json" -w '%{http_code}' -H "Authorization: Bearer $azure_access_token" "https://management.azure.com$1" 2> /dev/null || echo "000"
}
nb_failed=0

# 2. the subscription
code=$(azure_get "/subscriptions?api-version=2022-12-01")
if [ "$code" != "200" ]
then
    logerror "❌ can't list the subscriptions (HTTP $code): $(jq -r '.error.message // empty' "$azure_tmp_dir/out.json" 2> /dev/null)"
    exit 1
fi
subscriptions=$(jq -r '.value[] | "\(.subscriptionId)|\(.displayName)|\(.state)"' "$azure_tmp_dir/out.json")
if [ -z "$subscriptions" ]
then
    echo -e "❌ ${RED}Subscription${NC}: $who has no role on any subscription        👉 playground account azure setup"
    exit 1
fi
if [[ ! -n "$subscription" ]]
then
    if [ "$(echo "$subscriptions" | wc -l | tr -d ' ')" == "1" ]
    then
        subscription=$(echo "$subscriptions" | cut -d'|' -f2)
        logwarn "⚠️ AZURE_SUBSCRIPTION_NAME is not set, using the only subscription of $who: $subscription"
    else
        logerror "❌ AZURE_SUBSCRIPTION_NAME is not set and $who sees several subscriptions:"
        echo "$subscriptions" | cut -d'|' -f2 | sed 's/^/   /' >&2
        exit 1
    fi
fi
subscription_id=$(echo "$subscriptions" | awk -F'|' -v n="$subscription" '$2 == n { print $1; exit }')
if [ -z "$subscription_id" ]
then
    echo -e "❌ ${RED}Subscription${NC} $subscription: $who has no role on it (it sees: $(echo "$subscriptions" | cut -d'|' -f2 | tr '\n' ',' | sed 's/,$//; s/,/, /g'))"
    exit 1
fi
echo -e "✅ ${GREEN}Subscription${NC} $subscription ($subscription_id, $(echo "$subscriptions" | awk -F'|' -v n="$subscription" '$2 == n { print $3; exit }'))"

# 3. what the login may do on the subscription: the effective permissions of the caller, so roles given through a
# group count too (the assignedTo() filter of the role assignments API misses them for a user token)
code=$(azure_get "/subscriptions/$subscription_id/providers/Microsoft.Authorization/permissions?api-version=2022-04-01")
if [ "$code" == "200" ]
then
    while IFS='|' read -r role role_id why
    do
        # with --example: the RBAC role only for an example that assigns roles
        if [ -n "$example" ] && [ "$role" != "Contributor" ] && ! grep -q "az role assignment" "$example"
        then
            continue
        fi
        case "$role" in
            Contributor) action="Microsoft.Resources/subscriptions/resourceGroups/write" ;;
            *) action="Microsoft.Authorization/roleAssignments/write" ;;
        esac
        # an action is granted when one of the actions of a permission matches it (wildcards) and none of its notActions
        if jq -e --arg a "$action" '
            def matches($p): ($a | ascii_downcase) | test("^" + ($p | ascii_downcase | gsub("\\."; "\\.") | gsub("\\*"; ".*")) + "$");
            [.value[] | (any(.actions[]; matches(.)) and (any(.notActions[]; matches(.)) | not))] | any' \
            "$azure_tmp_dir/out.json" > /dev/null 2>&1
        then
            echo -e "✅ ${GREEN}Role $role${NC} (or broader) on the subscription"
        else
            if [ "$who" == "your account" ]
            then
                echo -e "❌ ${RED}Role $role${NC}: missing on the subscription        👉 ask an Owner of the subscription to grant it to you (or to a group you are in)"
            else
                echo -e "❌ ${RED}Role $role${NC}: missing on the subscription        👉 playground account azure setup"
            fi
            echo "      needed for: $why"
            nb_failed=$((nb_failed + 1))
        fi
    done < <(azure_setup_roles)
else
    echo -e "⚠️ ${YELLOW}Roles${NC}: can't read the permissions on the subscription (HTTP $code $(jq -r '.error.code // empty' "$azure_tmp_dir/out.json" 2> /dev/null))"
fi

# 4. resource providers
code=$(azure_get "/subscriptions/$subscription_id/providers?api-version=2021-04-01&\$select=namespace,registrationState")
if [ "$code" == "200" ]
then
    while IFS='|' read -r provider examples
    do
        if [ -n "$example" ] && ! azure_example_uses_provider "$provider"
        then
            continue
        fi
        state=$(jq -r --arg p "$provider" '.value[] | select(.namespace | ascii_downcase == ($p | ascii_downcase)) | .registrationState' "$azure_tmp_dir/out.json")
        if [ "$state" == "Registered" ]
        then
            echo -e "✅ ${GREEN}$provider${NC}"
        elif [ "$state" == "Registering" ]
        then
            echo -e "⏳ ${YELLOW}$provider${NC}: registering (takes a few minutes)"
        else
            echo -e "❌ ${RED}$provider${NC}: ${state:-unknown}        👉 az provider register --namespace $provider --subscription $subscription_id"
            echo "      needed by: $examples"
            nb_failed=$((nb_failed + 1))
        fi
    done < <(azure_setup_providers)
else
    echo -e "⚠️ ${YELLOW}Resource providers${NC}: can't list them (HTTP $code)"
fi

# 5. the extra service principals CI uses instead of creating Entra apps: the examples only read them when
# GITHUB_RUN_NUMBER is set (locally they create their own Entra app), so they are only checked there
[ -n "$GITHUB_RUN_NUMBER" ] && for pair in "AZURE_LOGS_CLIENT_ID|AZURE_LOGS_CLIENT_SECRET|log analytics v2 and kusto sinks" \
            "AZURE_DATALAKE_CLIENT_ID|AZURE_DATALAKE_CLIENT_PASSWORD|data lake gen2 sink" \
            "AZURE_COGNITIVE_APP_ID|AZURE_COGNITIVE_APP_PASSWORD|cognitive search sink"
do
    id_var="${pair%%|*}"
    rest="${pair#*|}"
    secret_var="${rest%%|*}"
    examples="${rest#*|}"
    id_value="$(azure_check_value "$id_var")"
    secret_value="$(azure_check_value "$secret_var")"
    if [ -z "$id_value" ] || [ -z "$secret_value" ]
    then
        continue
    fi
    if out=$(azure_sp_token "$tenant" "$id_value" "$secret_value")
    then
        echo -e "✅ ${GREEN}$id_var${NC} / $secret_var log in ($examples)"
    else
        echo -e "❌ ${RED}$id_var${NC} / $secret_var: $(echo "$out" | jq -r '.error_description' 2> /dev/null | cut -c1-120)"
        cause=$(azure_explain_login_error "$out")
        [ -n "$cause" ] && echo "      ${cause//AZ_CLIENT_SECRET/$secret_var}"
        echo "      needed by: $examples"
        nb_failed=$((nb_failed + 1))
    fi
done

# 6. resource groups your examples left behind (they are named pg<user>...)
user_prefix="pg$(echo "${USER}" | tr -d '._-' | tr '[:upper:]' '[:lower:]')"
code=$(azure_get "/subscriptions/$subscription_id/resourcegroups?api-version=2021-04-01")
if [ "$code" == "200" ]
then
    leftovers=$(jq -r --arg p "$user_prefix" '.value[].name | select(ascii_downcase | startswith($p))' "$azure_tmp_dir/out.json")
    if [ -n "$leftovers" ]
    then
        echo -e "⚠️ ${YELLOW}$(echo "$leftovers" | wc -l | tr -d ' ') resource group(s)${NC} left by your examples: $(echo "$leftovers" | tr '\n' ' ')"
        echo "      👉 playground cloud-resources cleanup --resource azure --dry-run"
    fi
fi

echo ""
if [ $nb_failed -gt 0 ]
then
    logwarn "⚠️ $nb_failed check(s) failed: the examples listed above would fail (new roles can take a few minutes to apply)"
else
    if [ -n "$example" ]
    then
        log "🎉 subscription $subscription is ready for $example_rel"
    else
        log "🎉 subscription $subscription is ready for the Azure examples"
    fi
fi

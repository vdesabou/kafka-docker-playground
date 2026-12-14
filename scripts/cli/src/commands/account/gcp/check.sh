project="${args[--project]}"
keyfile_arg="${args[--keyfile]}"
example_file="${args[--example]}"
example_rel=""
if [ -n "$example_file" ]
then
    example_file=$(cd "$(dirname "$example_file")" && pwd)/$(basename "$example_file")
    example_rel="${example_file#"$root_folder"/}"
fi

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

gcp_tmp_dir=$(mktemp -d -t playground-gcp-check.XXXXXX)
chmod 700 "$gcp_tmp_dir"
trap 'rm -rf "$gcp_tmp_dir"' EXIT
keyfile="$gcp_tmp_dir/keyfile.json"

# credentials resolution: --keyfile, else GCP_KEYFILE_CONTENT (SA key), else the file of 'playground account
# gcp setup' (SA key), else the ADC of 'gcloud auth application-default login' (authorized_user, no key to rotate)
profile="$(get_active_secret_profile)"
if [[ -n "$keyfile_arg" ]]
then
    cp "$keyfile_arg" "$keyfile"
    key_source="$keyfile_arg"
else
    content="$(secret_get GCP_KEYFILE_CONTENT "$profile" 2> /dev/null || true)"
    if [ -n "$content" ]
    then
        gcp_content_to_keyfile "$content" > "$keyfile"
        key_source="GCP_KEYFILE_CONTENT"
    elif [ -n "$example_file" ] && [ "$(jq -r '.type // empty' "$(dirname "$example_file")/keyfile.json" 2> /dev/null)" == "service_account" ]
    then
        # what handle_gcp_credentials of the example uses after GCP_KEYFILE_CONTENT
        cp "$(dirname "$example_file")/keyfile.json" "$keyfile"
        key_source="$(dirname "$example_rel")/keyfile.json"
    elif [ -f "$(gcp_user_keyfile_path)" ]
    then
        cp "$(gcp_user_keyfile_path)" "$keyfile"
        key_source="$(gcp_user_keyfile_path)"
        logwarn "⚠️ GCP_KEYFILE_CONTENT is not set, the examples won't find this key: run playground account gcp setup"
    elif [ -f "$(gcp_adc_path)" ]
    then
        cp "$(gcp_adc_path)" "$keyfile"
        key_source="ADC ($(gcp_adc_path))"
    else
        logerror "❌ no credentials: GCP_KEYFILE_CONTENT is not set, $(gcp_user_keyfile_path) is missing, no ADC at $(gcp_adc_path)"
        logerror "👉 playground account gcp setup creates a service account and its key"
        logerror "   or, to use a key-less flow: gcloud auth application-default login"
        exit 1
    fi
fi
cred_type="$(gcp_credentials_type "$keyfile")"
if [ "$cred_type" != "service_account" ] && [ "$cred_type" != "authorized_user" ]
then
    logerror "❌ $key_source is not a valid GCP credentials file"
    logerror "   expected JSON with \"type\": \"service_account\" (SA key) or \"authorized_user\" (ADC)"
    exit 1
fi
# with --example: an example whose connector refuses ADC can't run without a key
if [ -n "$example_file" ] && [ "$cred_type" == "authorized_user" ] && gcp_example_needs_service_account_key "$example_file"
then
    logerror "❌ $example_rel needs a GCP service account key: its connector refuses ADC (gcloud auth application-default login)"
    logerror "👉 playground account gcp setup (stores the key as GCP_KEYFILE_CONTENT), or put a service account keyfile.json in $(dirname "$example_rel")"
    exit 1
fi
if [ "$cred_type" == "service_account" ]
then
    client_email=$(jq -r '.client_email' "$keyfile")
    key_project=$(jq -r '.project_id // empty' "$keyfile")
    private_key_id=$(jq -r '.private_key_id // empty' "$keyfile")
else
    client_email=$(command -v gcloud > /dev/null 2>&1 && gcloud config get-value account 2> /dev/null || echo "unknown")
    key_project=$(command -v gcloud > /dev/null 2>&1 && gcloud config get-value project 2> /dev/null || echo "")
    private_key_id=""
fi

if [[ ! -n "$project" ]]
then
    project="$(secret_get GCP_PROJECT "$profile" 2> /dev/null || true)"
fi
if [[ ! -n "$project" ]]
then
    if [ -n "$key_project" ]
    then
        project="$key_project"
        logwarn "⚠️ GCP_PROJECT is not set (the examples require it), using $project (from $([ "$cred_type" == "service_account" ] && echo "the key" || echo "gcloud config"))"
    else
        logerror "❌ no project: --project is not set, GCP_PROJECT secret is not set, and gcloud has no default project"
        logerror "👉 gcloud config set project <project-id>, or export GCP_PROJECT"
        exit 1
    fi
elif [ -n "$key_project" ] && [ "$project" != "$key_project" ]
then
    logwarn "⚠️ GCP_PROJECT is $project but $([ "$cred_type" == "service_account" ] && echo "the key belongs to" || echo "gcloud's default is") $key_project: some examples use one, some the other"
fi

# 1. login
if [ "$cred_type" == "service_account" ]
then
    log "🔑 OAuth login of $client_email (key ${private_key_id:0:12}…, from $key_source)"
    if ! gcp_jwt_token "$keyfile" > "$gcp_tmp_dir/token.out"
    then
        error=$(jq -r '.error // empty' "$gcp_tmp_dir/token.out" 2> /dev/null)
        description=$(jq -r '.error_description // empty' "$gcp_tmp_dir/token.out" 2> /dev/null)
        if [[ "$error" == "invalid_key" ]]
        then
            logerror "❌ $description"
        else
            logerror "❌ Google rejected the login: ${error:-$(cat "$gcp_tmp_dir/token.out")} ${description}"
        fi
        case "$description" in
            *"Invalid JWT Signature"*)
                logerror "   the key was deleted or disabled: run playground account gcp setup (it creates a new one), or switch to ADC with gcloud auth application-default login" ;;
            *"account not found"*)
                logerror "   the service account $client_email does not exist (deleted?): run playground account gcp setup" ;;
            *"Invalid JWT"*|*"iat"*|*"exp"*)
                logerror "   the clock of this machine is off: check the date" ;;
            *)
                if [[ "$error" == "invalid_key" ]]
                then
                    logerror "   the private_key of the key file is damaged: GCP_KEYFILE_CONTENT must be the output of jq -aRs . keyfile.json without the surrounding quotes"
                elif ! grep -q '{' "$gcp_tmp_dir/token.out"
                then
                    logerror "   oauth2.googleapis.com is not reachable from this machine (proxy, firewall?)"
                fi ;;
        esac
        exit 1
    fi
else
    log "🔑 OAuth login of $client_email via $key_source"
    if ! gcp_adc_token > "$gcp_tmp_dir/token.out"
    then
        error=$(jq -r '.error // empty' "$gcp_tmp_dir/token.out" 2> /dev/null)
        description=$(jq -r '.error_description // empty' "$gcp_tmp_dir/token.out" 2> /dev/null)
        logerror "❌ ADC rejected: ${error:-$(cat "$gcp_tmp_dir/token.out")} ${description}"
        case "$description" in
            *"Reauthentication is needed"*|*"invalid_grant"*|*"expired"*|*"revoked"*)
                logerror "   the ADC token is expired or revoked: run gcloud auth application-default login" ;;
            *gcloud*install*|*"gcloud is not installed"*)
                logerror "   install the Google Cloud SDK: brew install --cask google-cloud-sdk" ;;
        esac
        exit 1
    fi
fi
log "✅ login works"

# 2. one read-only call per API: name|url|examples|role
# In ADC mode, send the X-Goog-User-Project header too, so the APIs that require a quota project
# (e.g. firebasedatabase) bill it to $project instead of refusing the call. SA keys bill the SA's
# project automatically, so no extra header there.
function gcp_check_probe () {
    name="$1"
    url="$2"
    examples="$3"
    role="$4"
    api="$5"
    local quota_header=()
    if [ "$cred_type" == "authorized_user" ]
    then
        quota_header=(-H "X-Goog-User-Project: $project")
    fi
    code=$(curl -sS -m 30 -o "$gcp_tmp_dir/probe.json" -w '%{http_code}' -H "Authorization: Bearer $gcp_access_token" "${quota_header[@]}" "$url" 2> /dev/null) || code="000"
    if [ "$code" == "200" ]
    then
        echo -e "✅ ${GREEN}$name${NC}"
        return 0
    fi
    message=$(jq -r '.error.message // empty' "$gcp_tmp_dir/probe.json" 2> /dev/null | head -1 | cut -c1-160)
    reasons=$(jq -r '[.error.details[]?.reason // empty, .error.status // empty] | join(" ")' "$gcp_tmp_dir/probe.json" 2> /dev/null)
    if [[ "$message" == *"requires a quota project"* ]] || [[ "$message" == *"userProject"* ]]
    then
        echo -e "❌ ${RED}$name${NC}: ADC call rejected, no quota project        👉 gcloud auth application-default set-quota-project $project"
    elif [[ "$reasons" == *SERVICE_DISABLED* ]] || [[ "$message" == *"has not been used in project"* ]] || [[ "$message" == *"is disabled"* ]]
    then
        echo -e "❌ ${RED}$name${NC}: the API is not enabled        👉 gcloud services enable $api --project $project"
    elif [[ "$reasons" == *BILLING_DISABLED* ]] || [[ "$message" == *"billing"* ]] || [[ "$message" == *"Billing"* ]]
    then
        echo -e "❌ ${RED}$name${NC}: billing is not enabled on $project        👉 https://console.cloud.google.com/billing/linkedaccount?project=$project"
    elif [ "$code" == "403" ]
    then
        echo -e "❌ ${RED}$name${NC}: permission denied, missing role $role        👉 playground account gcp setup"
    else
        echo -e "❌ ${RED}$name${NC}: HTTP $code ${message}"
    fi
    echo "      needed by: $examples"
    [ -n "$message" ] && [ "$code" == "403" ] && echo "      Google says: $message"
    nb_failed=$((nb_failed + 1))
    return 1
}

nb_failed=0
gcp_check_probe "Cloud Storage" "https://storage.googleapis.com/storage/v1/b?project=$project&maxResults=1" \
    "gcs sink and source, dataproc sink" "roles/storage.admin" storage.googleapis.com || true
gcp_check_probe "Pub/Sub" "https://pubsub.googleapis.com/v1/projects/$project/topics?pageSize=1" \
    "pubsub source and sink" "roles/pubsub.admin" pubsub.googleapis.com || true
gcp_check_probe "BigQuery" "https://bigquery.googleapis.com/bigquery/v2/projects/$project/datasets?maxResults=1" \
    "bigquery sink and source" "roles/bigquery.admin" bigquery.googleapis.com || true
gcp_check_probe "Spanner" "https://spanner.googleapis.com/v1/projects/$project/instances?pageSize=1" \
    "spanner sink, debezium spanner source" "roles/spanner.admin" spanner.googleapis.com || true
gcp_check_probe "Bigtable" "https://bigtableadmin.googleapis.com/v2/projects/$project/instances" \
    "bigtable sink" "roles/bigtable.admin" bigtableadmin.googleapis.com || true
gcp_check_probe "Firestore" "https://firestore.googleapis.com/v1/projects/$project/databases" \
    "firestore sink" "roles/datastore.owner" firestore.googleapis.com || true
gcp_check_probe "Dataproc" "https://dataproc.googleapis.com/v1/projects/$project/regions/us-east1/clusters?pageSize=1" \
    "dataproc sink" "roles/dataproc.editor" dataproc.googleapis.com || true

# the function the cloud functions examples call must exist
if gcp_check_probe "Cloud Functions" "https://cloudfunctions.googleapis.com/v2/projects/$project/locations/-/functions?pageSize=100" \
    "cloud functions sink (only to check that its function exists)" "roles/cloudfunctions.viewer" cloudfunctions.googleapis.com
then
    functions=$(jq -r '.functions[]?.name' "$gcp_tmp_dir/probe.json" | sed -E 's|.*/locations/([^/]+)/functions/(.*)|\2 (\1)|')
    for wanted in "function-1|connect-gcp-cloud-functions-sink" "function-11|fm-gcp-cloud-functions-gen2-sink"
    do
        fn="${wanted%%|*}"
        example="${wanted##*|}"
        if echo "$functions" | grep -q "^$fn (europe-west2)$"
        then
            echo "   ✅ function $fn in europe-west2 ($example)"
        else
            echo "   ⚠️ no function $fn in europe-west2, needed by $example unless GCP_FUNCTION_FUNCTION / GCP_FUNCTION_REGION point to another one"
        fi
    done
    if [ -n "$functions" ]
    then
        echo "      functions found: $(echo "$functions" | tr '\n' ',' | sed 's/,$//; s/,/, /g')"
    fi
fi

# the firebase examples write to the default Realtime Database of the project
if gcp_check_probe "Realtime Database" "https://firebasedatabase.googleapis.com/v1beta/projects/$project/locations/-/instances" \
    "firebase sink and source" "roles/firebasedatabase.admin" firebasedatabase.googleapis.com
then
    rtdb=$(jq -r '.instances[]? | select(.type == "DEFAULT_DATABASE") | .databaseUrl' "$gcp_tmp_dir/probe.json")
    if [ -n "$rtdb" ]
    then
        echo "   ✅ default database $rtdb"
        # the examples use a service account (admin access, bypasses the security rules): a database
        # readable without authentication is never needed, and internet scanners find it quickly
        public_code=$(curl -sS -m 15 -o /dev/null -w '%{http_code}' "${rtdb%/}/.json?shallow=true" 2> /dev/null) || public_code="000"
        if [ "$public_code" == "200" ]
        then
            echo "   ⚠️ the database is readable without authentication: set its rules to {\".read\": false, \".write\": false} (Firebase console > Realtime Database > Rules), the examples don't need open rules"
        fi
    else
        echo "   ⚠️ no default Realtime Database: create it in the Firebase console (Build > Realtime Database), needed by the firebase examples"
    fi
fi

# 3. project permissions of the examples that create IAM bindings or Dataproc clusters
permissions='["resourcemanager.projects.setIamPolicy","iam.serviceAccounts.actAs"]'
perm_quota_header=()
if [ "$cred_type" == "authorized_user" ]
then
    perm_quota_header=(-H "X-Goog-User-Project: $project")
fi
code=$(curl -sS -m 30 -o "$gcp_tmp_dir/perms.json" -w '%{http_code}' -X POST -H "Authorization: Bearer $gcp_access_token" \
    "${perm_quota_header[@]}" -H "Content-Type: application/json" -d "{\"permissions\": $permissions}" \
    "https://cloudresourcemanager.googleapis.com/v1/projects/$project:testIamPermissions" 2> /dev/null) || code="000"
if [ "$code" == "200" ]
then
    granted=$(jq -r '.permissions[]?' "$gcp_tmp_dir/perms.json")
    if echo "$granted" | grep -qx "resourcemanager.projects.setIamPolicy"
    then
        echo -e "✅ ${GREEN}Project IAM${NC}: can grant roles (firestore sink)"
    else
        echo -e "❌ ${RED}Project IAM${NC}: can't grant roles, missing role roles/resourcemanager.projectIamAdmin        👉 playground account gcp setup"
        echo "      needed by: firestore sink"
        nb_failed=$((nb_failed + 1))
    fi
    if echo "$granted" | grep -qx "iam.serviceAccounts.actAs"
    then
        echo -e "✅ ${GREEN}Service Account User${NC}: can start Dataproc clusters"
    else
        # only a project level grant is visible here, not one on the compute service account itself
        echo -e "⚠️ ${YELLOW}Service Account User${NC}: no roles/iam.serviceAccountUser on the project (fine if it is granted on the default compute service account)        👉 playground account gcp setup"
        echo "      needed by: dataproc sink"
    fi
else
    message=$(jq -r '.error.message // empty' "$gcp_tmp_dir/perms.json" 2> /dev/null | head -1 | cut -c1-160)
    echo -e "⚠️ ${YELLOW}Project IAM${NC}: can't test the project permissions (HTTP $code ${message})"
fi

# 4. with ADC (no service account key), the examples whose connector refuses it
key_examples=""
if [ -z "$example_file" ] && [ "$cred_type" == "authorized_user" ]
then
    key_examples=$(gcp_examples_needing_service_account_key)
    if [ -n "$key_examples" ]
    then
        echo -e "⚠️ ${YELLOW}ADC, no service account key${NC}: $(echo "$key_examples" | wc -l | tr -d ' ') examples need one (their connector refuses ADC), they stop before starting anything        👉 playground account gcp setup"
        echo "      $(echo "$key_examples" | tr '\n' ' ')"
    fi
fi

echo ""
if [ $nb_failed -gt 0 ]
then
    logwarn "⚠️ $nb_failed check(s) failed: the examples listed above would fail (new roles can take 2 minutes to apply)"
elif [ -n "$example_file" ]
then
    log "🎉 project $project is ready for $example_rel"
elif [ -n "$key_examples" ]
then
    log "🎉 project $project is ready for the GCP examples that run with ADC (the ones listed above need a service account key)"
else
    log "🎉 project $project is ready for the GCP examples"
fi

owner="${args[--owner-principal]}"
json="${args[--json]}"
verbose="${args[--verbose]}"

describe_args=(--describe)
[[ -n "$owner" ]] && describe_args+=(--owner-principal "$owner")

[[ -z "$json" ]] && log "🔎 Delegation tokens${owner:+ of $owner}"
output=$(run_kafka_admin_tool kafka-delegation-tokens "${describe_args[@]}" 2>&1) || true
if echo "$output" | grep -v -E "^[[:space:]]+at " | grep -q -E "Error|Exception|Missing required"
then
    delegation_token_failed "$output" "describe"
fi
rows=$(echo "$output" | delegation_token_rows)

if [[ -n "$json" ]]
then
    delegation_token_rows_to_json "$rows"
    exit 0
fi
if [[ -z "$rows" ]]
then
    log "🎟️ no delegation token${owner:+ for $owner}"
    if [[ -z "$owner" ]]
    then
        log "🎓 without --owner-principal, kafka-delegation-tokens only asks for the tokens of the \"current user\" and can list none: try --owner-principal User:<owner>"
    fi
    exit 0
fi
{
    printf 'TOKEN ID\tHMAC\tOWNER\tREQUESTER / RENEWERS\tISSUED\tEXPIRES\tMAX DATE\n'
    printf '%s\n' "$rows"
} | column -t -s $'\t'

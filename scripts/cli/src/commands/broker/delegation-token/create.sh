renewer="${args[--renewer-principal]}"
max_life="${args[--max-life-time-period]}"
json="${args[--json]}"
verbose="${args[--verbose]}"

create_args=(--create --max-life-time-period "$max_life")
[[ -n "$renewer" ]] && create_args+=(--renewer-principal "$renewer")

[[ -z "$json" ]] && log "🎟️ Creating a delegation token${renewer:+ with renewer $renewer}"
output=$(run_kafka_admin_tool kafka-delegation-tokens "${create_args[@]}" 2>&1) || true
rows=$(echo "$output" | delegation_token_rows)
if [[ -z "$rows" ]]
then
    delegation_token_failed "$output" "create"
fi

if [[ -n "$json" ]]
then
    delegation_token_rows_to_json "$rows" | jq '.[0]'
    exit 0
fi
{
    printf 'TOKEN ID\tHMAC\tOWNER\tREQUESTER / RENEWERS\tISSUED\tEXPIRES\tMAX DATE\n'
    printf '%s\n' "$rows"
} | column -t -s $'\t'
token_id=$(echo "$rows" | head -1 | cut -f1)
log "🔑 a client logs in with this token with SASL/SCRAM (the mechanism of the listener) and:"
echo "sasl.jaas.config=org.apache.kafka.common.security.scram.ScramLoginModule required username=\"$token_id\" password=\"<HMAC>\" tokenauth=\"true\";"

hmac="${args[--hmac]}"
expiry_period="${args[--expiry-time-period]}"
verbose="${args[--verbose]}"

if [ "$expiry_period" == "-1" ]
then
    log "⌛ Expiring the delegation token right away"
else
    log "⌛ Expiring the delegation token in $expiry_period ms"
fi
output=$(run_kafka_admin_tool kafka-delegation-tokens --expire --expiry-time-period "$expiry_period" --hmac "$hmac" 2>&1) || true
if echo "$output" | grep -v -E "^[[:space:]]+at " | grep -q -E "Error|Exception|Missing required"
then
    delegation_token_failed "$output" "expire"
fi
echo "$output" | grep -v -E "^$|SLF4J|log4j"
log "✅ Delegation token expired"

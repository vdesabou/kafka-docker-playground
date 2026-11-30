hmac="${args[--hmac]}"
renew_period="${args[--renew-time-period]}"
verbose="${args[--verbose]}"

log "🔁 Renewing the delegation token (renew time period: $renew_period ms)"
output=$(run_kafka_admin_tool kafka-delegation-tokens --renew --renew-time-period "$renew_period" --hmac "$hmac" 2>&1) || true
if echo "$output" | grep -v -E "^[[:space:]]+at " | grep -q -E "Error|Exception|Missing required"
then
    delegation_token_failed "$output" "renew"
fi
echo "$output" | grep -v -E "^$|SLF4J|log4j"
log "✅ Delegation token renewed"

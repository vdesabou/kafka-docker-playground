days="${args[days]}"
if [ "$days" != "0" ] && [ "$days" -lt "$CCLOUD_API_KEY_MIN_LIFETIME_DAYS" ]
then
  logerror "❌ ccloud-api-key-expiration-days must be 0 (no expiration) or at least $CCLOUD_API_KEY_MIN_LIFETIME_DAYS: stored keys are replaced $CCLOUD_API_KEY_RENEW_DAYS days before they expire, before Confluent Cloud starts emailing about keys that expire within 30 days"
  exit 1
fi
log "⏳ configuring ccloud-api-key-expiration-days with $days"
playground config set ccloud-api-key-expiration-days "$days"

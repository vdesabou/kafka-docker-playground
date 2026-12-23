days="${args[days]}"
if [ "$days" != "0" ] && [ "$days" -lt 14 ]
then
  logerror "❌ ccloud-api-key-expiration-days must be 0 (no expiration) or at least 14: stored keys are replaced 7 days before they expire"
  exit 1
fi
log "⏳ configuring ccloud-api-key-expiration-days with $days"
playground config set ccloud-api-key-expiration-days "$days"

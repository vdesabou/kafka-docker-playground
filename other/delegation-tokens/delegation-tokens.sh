#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# KRaft: the override sets delegation.token.secret.key on the controller, a service of the KRaft environments only
# (before CP 8.0, the playground starts ZooKeeper unless ENABLE_KRAFT is set)
if ! version_gt $TAG_BASE "7.99.99"
then
    logwarn "this example uses the KRaft controller of the playground: CP 8.0 or later"
    exit 111
fi

# always the sasl-scram environment (CI exports PLAYGROUND_ENVIRONMENT=plaintext for every test), like other/rbac-centralized-acls,
# except on cfk and ccloud
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]] || [[ "$PLAYGROUND_ENVIRONMENT" == "ccloud" ]]
then
    logwarn "delegation tokens piggyback on SASL/SCRAM: this example needs the sasl-scram environment"
    exit 111
fi
PLAYGROUND_ENVIRONMENT="sasl-scram"

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.sasl-scram.yml"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# expiry date of token $1 (playground broker delegation-token describe --json), empty when the token is gone
function token_expiry () {
    playground broker delegation-token describe --owner-principal User:client --json | jq -r --arg id "$1" '.[] | select(.token_id == $id) | .expiry_date'
}

log "Step 1: create a delegation token, as user client (the SCRAM user of the CLI in the sasl-scram environment)"
token=$(playground broker delegation-token create --json)
TOKEN_ID=$(echo "$token" | jq -r .token_id)
HMAC=$(echo "$token" | jq -r .hmac)
if [ -z "$TOKEN_ID" ] || [ "$TOKEN_ID" == "null" ] || [ -z "$HMAC" ] || [ "$HMAC" == "null" ]
then
    logerror "❌ could not read the token id and the HMAC of the new token: $token"
    exit 1
fi
log "✅ token $TOKEN_ID created"

# --owner-principal: without an owner, kafka-delegation-tokens asks for the tokens of the "current user" and lists none
playground broker delegation-token describe --owner-principal User:client
expiry_before=$(token_expiry "$TOKEN_ID")
if [ -z "$expiry_before" ]
then
    logerror "❌ token $TOKEN_ID is not in playground broker delegation-token describe"
    exit 1
fi
log "✅ token $TOKEN_ID expires on $expiry_before (delegation.token.expiry.time.ms of the brokers, 24 hours by default)"

# the client of the token: SASL/SCRAM with the token id as username, the HMAC as password, and tokenauth="true"
TOKEN_JAAS="sasl.jaas.config=org.apache.kafka.common.security.scram.ScramLoginModule required username=\"$TOKEN_ID\" password=\"$HMAC\" tokenauth=\"true\";"

log "Step 2: a producer and a consumer log in with the token (no SCRAM credential of their own)"
playground topic create --topic orders --nb-partitions 1
playground topic produce -t orders --nb-messages 10 --value "order-%g" --producer-property "$TOKEN_JAAS"
playground topic consume --topic orders --min-expected-messages 10 --timeout 60 --consumer-property "$TOKEN_JAAS"
log "✅ the producer and the consumer of the token sent and read the 10 records"

# the new expiry date is now + the renew period, and the period is capped at delegation.token.expiry.time.ms (24 hours by
# default): renewing for 48 hours right after the creation gives the same date. A 1 hour renew shows that the date moves
log "Step 3: renew the token for 1 hour: its expiry date becomes now + 1 hour (the period is capped at delegation.token.expiry.time.ms)"
playground broker delegation-token renew --hmac "$HMAC" --renew-time-period 3600000
expiry_after=$(token_expiry "$TOKEN_ID")
if [ -z "$expiry_after" ] || [ "$expiry_after" == "$expiry_before" ]
then
    logerror "❌ the expiry date of token $TOKEN_ID did not change after the renew: '$expiry_before' then '$expiry_after'"
    exit 1
fi
log "✅ token $TOKEN_ID now expires on $expiry_after (was $expiry_before)"

log "Step 4: expire the token right away (--expiry-time-period -1)"
playground broker delegation-token expire --hmac "$HMAC" --expiry-time-period -1
MAX_WAIT=60
CUR_WAIT=0
while [ -n "$(token_expiry "$TOKEN_ID")" ]
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [ $CUR_WAIT -ge $MAX_WAIT ]
    then
        logerror "❌ token $TOKEN_ID is still listed $MAX_WAIT seconds after it expired"
        playground broker delegation-token describe --owner-principal User:client
        exit 1
    fi
done
log "✅ token $TOKEN_ID is no longer listed"

log "The producer of the expired token is refused"
set +e
playground topic produce -t orders --nb-messages 1 --value "order-after-expiry-%g" \
    --producer-property "$TOKEN_JAAS" --producer-property max.block.ms=15000 > "$TMP_DIR/produce-expired.log" 2>&1
rc=$?
set -e
grep -E -i "authentication failed|SaslAuthenticationException|invalid credentials" "$TMP_DIR/produce-expired.log" | head -3 || true
if [ $rc -eq 0 ] || ! grep -q -E -i "authentication failed|SaslAuthenticationException|invalid credentials" "$TMP_DIR/produce-expired.log"
then
    logerror "❌ the producer of the expired token should be refused with an authentication error (exit code $rc)"
    cat "$TMP_DIR/produce-expired.log"
    exit 1
fi
log "✅ the producer of the expired token was refused with an authentication error"

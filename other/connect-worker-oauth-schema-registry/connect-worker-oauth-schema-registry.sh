#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# A Connect worker that authenticates to Kafka AND to Schema Registry with OAuth (OIDC), without RBAC.
# Kafka OAuth is the sasl-oauthbearer environment; this example adds OAuth on the Schema Registry REST API
# (authentication only, no authorizer, no role bindings) and the bearer auth of the worker's value converter.

if ! version_gt $TAG_BASE "7.6.99"
then
    logwarn "OAuth authentication of the Schema Registry REST API needs CP 7.7 or later"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"sasl-oauthbearer"}
if [ "$PLAYGROUND_ENVIRONMENT" != "sasl-oauthbearer" ]
then
    logwarn "this example secures Schema Registry with the Keycloak of the sasl-oauthbearer environment: that environment only"
    exit 111
fi

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.sasl-oauthbearer.yml"

# token endpoint on the host (Keycloak is published on 8180), the issuer in the token is http://keycloak:8080
# (KC_HOSTNAME), which is what Schema Registry expects
KEYCLOAK_TOKEN_URL="http://localhost:8180/realms/kafka/protocol/openid-connect/token"

function get_token () {
    client_id="$1"
    client_secret="$2"
    curl -s --fail "$KEYCLOAK_TOKEN_URL" \
        -d "grant_type=client_credentials" \
        --data-urlencode "client_id=${client_id}" \
        --data-urlencode "client_secret=${client_secret}" | jq -r '.access_token'
}

log "1️⃣ The Schema Registry REST API rejects an anonymous call with HTTP 401"
status=$(curl -s -o /dev/null -w '%{http_code}' http://localhost:8081/subjects)
echo "HTTP $status"
if [ "$status" != "401" ]
then
    logerror "❌ expected HTTP 401 without a token, got $status (is OAuth enabled on Schema Registry?)"
    exit 1
fi
log "✅ HTTP 401 without a token"

log "2️⃣ With a bearer token of the realm (Keycloak client 'client'), the same call succeeds"
TOKEN=$(get_token client client-secret)
if [ -z "$TOKEN" ] || [ "$TOKEN" == "null" ]
then
    logerror "❌ could not get a token from Keycloak"
    exit 1
fi
status=$(curl -s -o /dev/null -w '%{http_code}' -H "Authorization: Bearer $TOKEN" http://localhost:8081/subjects)
echo "HTTP $status"
if [ "$status" != "200" ]
then
    logerror "❌ expected HTTP 200 with a token, got $status"
    exit 1
fi
log "✅ HTTP 200 with a token"

log "3️⃣ A datagen source: it inherits the worker's AvroConverter, so the worker registers the schema in Schema Registry with its own OAuth token (the connector sets no value.converter, so it keeps the worker's bearer auth)"
playground connector create-or-update --connector datagen-oauth << EOF
{
      "connector.class": "io.confluent.kafka.connect.datagen.DatagenConnector",
      "kafka.topic": "customers-oauth",
      "quickstart": "users",
      "max.interval": 100,
      "iterations": "100",
      "tasks.max": "1"
}
EOF

MAX_WAIT=60
CUR_WAIT=0
log "⏳ Waiting up to $MAX_WAIT seconds for the subject customers-oauth-value to appear (registered by the worker, with OAuth)"
while true
do
    subjects=$(curl -s -H "Authorization: Bearer $(get_token client client-secret)" http://localhost:8081/subjects)
    if echo "$subjects" | grep -q "customers-oauth-value"
    then
        break
    fi
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
    then
        logerror "❌ the worker did not register customers-oauth-value within $MAX_WAIT seconds (subjects: $subjects)"
        playground connector diagnose --connector datagen-oauth
        exit 1
    fi
    sleep 5
done
echo "$subjects"
log "✅ the worker authenticated to Schema Registry with OAuth and registered customers-oauth-value"

log "4️⃣ The registered schema, read back with a token"
curl -s -H "Authorization: Bearer $(get_token client client-secret)" http://localhost:8081/subjects/customers-oauth-value/versions/1 | jq -r '.schema' | jq -r '.name // "(schema registered)"'

log "✅ a Connect worker with OAuth to Kafka and to Schema Registry, no RBAC, no basic auth, no certificate"

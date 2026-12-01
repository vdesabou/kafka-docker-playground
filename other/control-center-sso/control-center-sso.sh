#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the Control Center of CP 8 (next-gen): "This documentation covers Control Center, the version included with Confluent
# Platform 8.0 and later" (Control Center docs). The playground runs it from CP 8.0
if ! version_gt $TAG_BASE "7.99.99"
then
    logwarn "this example uses the Control Center of CP 8 (next-gen): CP 8.0 or later"
    exit 111
fi

# always the rbac-sasl-plain environment (CI exports PLAYGROUND_ENVIRONMENT=plaintext for every test): SSO for Control
# Center needs RBAC ("Confirm role-based access control (RBAC) is enabled on your cluster"), and rbac-sasl-plain is the
# RBAC environment with Control Center
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]] || [[ "$PLAYGROUND_ENVIRONMENT" == "ccloud" ]]
then
    logwarn "this example needs the MDS and the Control Center of the rbac-sasl-plain environment"
    exit 111
fi
PLAYGROUND_ENVIRONMENT="rbac-sasl-plain"
export ENABLE_CONTROL_CENTER=true

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.rbac-sasl-plain.yml"

C3_URL="http://localhost:9021"
MDS_URL="http://localhost:8091"
ISSUER="http://localhost:8180/realms/c3"
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# wait until $1 answers with HTTP $2 (curl from the host), at most $3 seconds
function wait_for_http () {
    local url="$1" expected="$2" max_wait="${3:-180}" cur_wait=0 code
    while true
    do
        code=$(curl -s -o /dev/null -w '%{http_code}' "$url" || true)
        [ "$code" == "$expected" ] && break
        sleep 5
        cur_wait=$(( cur_wait+5 ))
        if [ $cur_wait -ge $max_wait ]
        then
            logerror "❌ $url answers HTTP $code after $max_wait seconds, expected $expected"
            exit 1
        fi
    done
}

# value of header $2 in the response headers file $1 (first match, without the trailing CR)
function header () {
    grep -i "^$2:" "$1" | head -1 | sed -E "s/^[^:]+: *//" | tr -d '\r'
}

log "Step 1: Keycloak (realm c3, client c3-sso) is the identity provider of the Control Center users"
wait_for_http "$ISSUER/.well-known/openid-configuration" 200 180
issuer=$(curl -s "$ISSUER/.well-known/openid-configuration" | jq -r .issuer)
if [ "$issuer" != "$ISSUER" ]
then
    logerror "❌ the issuer of Keycloak is '$issuer', expected $ISSUER (the confluent.oidc.idp.issuer of MDS)"
    exit 1
fi
log "✅ OIDC discovery document of Keycloak: issuer $issuer"

# MDS calls the token and JWKS endpoints of Keycloak from the broker container (back channel, http://keycloak:8080):
# step 5 (the code exchange) proves it (the broker image has no curl)

log "Step 2: alice (Keycloak user) gets SystemAdmin on the Kafka cluster: an SSO user still needs role bindings"
playground rbac role-binding create --principal User:alice --role SystemAdmin --scope kafka

log "Step 3: Control Center sends an SSO login to Keycloak (authorization code flow)"
wait_for_http "$C3_URL" 200 300
# what the "Log in via SSO" button of Control Center does: caller is the base URL of the MDS proxy of Control Center,
# MDS builds the callback from it (caller + /security/1.0/oidc/authorization-code/callback)
curl -s -o /dev/null -D "$TMP_DIR/authenticate.headers" -c "$TMP_DIR/cookies" -b "$TMP_DIR/cookies" \
    "$C3_URL/api/metadata/security/1.0/oidc/authenticate?caller=http%3A%2F%2Flocalhost%3A9021%2Fapi%2Fmetadata"
status=$(head -1 "$TMP_DIR/authenticate.headers" | tr -d '\r')
authorize_url=$(header "$TMP_DIR/authenticate.headers" location)
log "$status"
log "Location: $authorize_url"
if [[ "$status" != *" 302"* ]] && [[ "$status" != *" 303"* ]] || [[ "$authorize_url" != "$ISSUER/protocol/openid-connect/auth"* ]] \
    || [[ "$authorize_url" != *"client_id=c3-sso"* ]] || [[ "$authorize_url" != *"api%2Fmetadata%2Fsecurity%2F1.0%2Foidc%2Fauthorization-code%2Fcallback"* ]]
then
    logerror "❌ Control Center did not redirect the SSO login to the authorization endpoint of Keycloak with client_id=c3-sso and the callback of Control Center"
    cat "$TMP_DIR/authenticate.headers"
    exit 1
fi
log "✅ Control Center redirects the SSO login to Keycloak, with client_id=c3-sso and the callback /api/metadata/security/1.0/oidc/authorization-code/callback"

log "Step 4: alice logs in on the Keycloak login page (the browser part, scripted with curl)"
curl -s -c "$TMP_DIR/cookies" -b "$TMP_DIR/cookies" "$authorize_url" > "$TMP_DIR/login.html"
login_action=$(grep -oE 'action="[^"]+"' "$TMP_DIR/login.html" | head -1 | sed -E 's/^action="//; s/"$//; s/&amp;/\&/g')
if [[ "$login_action" != "$ISSUER/login-actions/authenticate"* ]]
then
    logerror "❌ no login form of Keycloak at the authorization URL"
    head -c 2000 "$TMP_DIR/login.html"
    exit 1
fi
curl -s -o /dev/null -D "$TMP_DIR/login.headers" -c "$TMP_DIR/cookies" -b "$TMP_DIR/cookies" \
    --data-urlencode "username=alice" --data-urlencode "password=alice-secret" --data-urlencode "credentialId=" \
    "$login_action"
callback_url=$(header "$TMP_DIR/login.headers" location)
if [[ "$callback_url" != *"/oidc/authorization-code/callback"* ]] || [[ "$callback_url" != *"code="* ]]
then
    logerror "❌ Keycloak did not send alice back to the callback of Control Center with an authorization code"
    cat "$TMP_DIR/login.headers"
    exit 1
fi
log "✅ Keycloak sends alice back to Control Center with an authorization code: ${callback_url%%\?*}?state=…&code=…"

log "Step 5: Control Center (MDS) exchanges the code for the tokens of alice, and opens her session (cookie auth_token)"
# the state cookie o2state is Secure: pass it explicitly, curl may not send a Secure cookie over http
o2state=$(awk '$6 == "o2state" { print $7 }' "$TMP_DIR/cookies" | tail -1)
curl -s -o /dev/null -D "$TMP_DIR/callback.headers" -c "$TMP_DIR/cookies" -b "$TMP_DIR/cookies" \
    ${o2state:+-H "Cookie: o2state=$o2state"} "$callback_url"
auth_token=$(grep -i "^set-cookie: auth_token=" "$TMP_DIR/callback.headers" | head -1 | sed -E 's/^[^=]+=//; s/;.*//; s/^"//; s/"$//' | tr -d '\r')
if [ -z "$auth_token" ]
then
    logerror "❌ no session cookie auth_token after the callback: the code exchange with Keycloak failed"
    cat "$TMP_DIR/callback.headers"
    playground container logs -c broker --no-follow --tail all 2>/dev/null | grep -iE "oidc|sso|IdpAuth|InvalidState|InvalidCode" | grep -v "^\s*at " | tail -10 | cut -c 1-400
    exit 1
fi
log "✅ session of alice opened: $(header "$TMP_DIR/callback.headers" location) with the cookie auth_token"

# the session token is a JWT issued by MDS: its subject is the principal of the role bindings
claims=$(echo "$auth_token" | cut -d. -f2 | tr '_-' '/+' | awk '{ l = length($0) % 4; if (l == 2) $0 = $0 "=="; else if (l == 3) $0 = $0 "="; print }' | base64 -d 2>/dev/null || true)
subject=$(echo "$claims" | jq -r .sub 2>/dev/null || true)
log "claims of the session token: $(echo "$claims" | jq -c '{sub, iss, groups, exp}' 2>/dev/null || echo "$claims")"
if [ "$subject" != "alice" ]
then
    logerror "❌ the subject of the session token is '$subject', expected alice (confluent.oidc.idp.sub.claim.name=preferred_username)"
    exit 1
fi
log "✅ the session token of MDS is for User:alice"

log "Step 6: the session token works on the MDS API, like the calls of Control Center for alice"
code=$(curl -s -o "$TMP_DIR/roles.json" -w '%{http_code}' -H "Authorization: Bearer $auth_token" "$MDS_URL/security/1.0/roles")
code_without=$(curl -s -o /dev/null -w '%{http_code}' "$MDS_URL/security/1.0/roles")
if [ "$code" != "200" ]
then
    logerror "❌ GET /security/1.0/roles with the session token of alice: HTTP $code (expected 200)"
    head -c 1000 "$TMP_DIR/roles.json"
    exit 1
fi
log "✅ GET $MDS_URL/security/1.0/roles with the session token of alice: HTTP 200 ($(jq -r 'length' "$TMP_DIR/roles.json" 2>/dev/null) roles)"
if [ "$code_without" == "401" ] || [ "$code_without" == "403" ]
then
    log "✅ the same call without the token: HTTP $code_without"
else
    logwarn "the same call without the token answered HTTP $code_without (401 expected)"
fi

log "Open $C3_URL in a browser and click \"Log in via SSO\": alice / alice-secret (Keycloak admin console: http://localhost:8180/admin, admin / admin)"

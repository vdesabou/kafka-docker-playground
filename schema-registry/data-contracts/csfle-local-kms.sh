#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "7.99.99"
then
    logwarn "client-side field level encryption on Confluent Platform needs CP 8.0 or later"
    exit 111
fi

# a Confluent Enterprise license with the CSFLE Add-On (playground secrets set CSFLE_LICENSE): playground run loads it
# from the secrets because of the "Export it as environment variable" message below. Skipped without it
CSFLE_LICENSE=${CSFLE_LICENSE:-$1}
if [ -z "$CSFLE_LICENSE" ]
then
    logwarn "CSFLE_LICENSE is not set. Export it as environment variable or pass it as argument (a Confluent Enterprise license with the CSFLE Add-On, used for confluent.license and confluent.license.addon.csfle)"
    exit 111
fi
export CSFLE_LICENSE

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.csfle.yml"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# the local KMS: the key encryption key (KEK) is derived from this secret, which only the producer and the
# authorized consumers have (no cloud KMS, no credentials)
LOCAL_SECRET=$(openssl rand -base64 16)
CREDIT_CARD="4111-1111-1111-1111"

playground topic create --topic payments --nb-partitions 1

log "Data contract of payments-value: field creditCard tagged PII (confluent:tags), and an ENCRYPT rule on the PII tag with the local KMS (data/payment_encrypt_ruleset.json)"
cat "${DIR}/data/payment_pii.avsc"
cat "${DIR}/data/payment_encrypt_ruleset.json"
playground schema register --subject payments-value --schema "@${DIR}/data/payment_pii.avsc" --rule-set "@${DIR}/data/payment_encrypt_ruleset.json"
schema_id=$(playground schema get --subject payments-value --version latest --json | jq -r '.[0].id')
if [ "$(playground schema get --subject payments-value --version latest --json | jq -r '.[0].ruleSet // empty')" == "" ]
then
    # without its rule set, the producer would send creditCard in clear
    logerror "❌ Schema Registry dropped the rule set of payments-value: the resource extensions did not load. Schema Registry logs:"
    playground container logs -c schema-registry --no-follow 2>/dev/null | grep -iE "extension|dekregistry|licen|Exception|ERROR" | grep -v "^\s*at " | head -20 | cut -c 1-600
    exit 1
fi
playground schema describe --subject payments-value

log "The producer encrypts creditCard before sending: it creates the KEK local-kek1 and a data encryption key (DEK) in the DEK Registry of Schema Registry"
playground topic produce -t payments --nb-messages 1 --value "${DIR}/data/payment_pii.avsc" --value-schema-id "$schema_id" \
    --env "LOCAL_SECRET=$LOCAL_SECRET" \
    --forced-value "{\"id\": 1, \"amount\": 42.5, \"creditCard\": \"$CREDIT_CARD\"}"

log "An authorized consumer (with LOCAL_SECRET) decrypts creditCard"
playground topic consume --topic payments --min-expected-messages 1 --timeout 60 \
    --env "LOCAL_SECRET=$LOCAL_SECRET" > "$TMP_DIR/consume-authorized.log" 2>&1
cat "$TMP_DIR/consume-authorized.log"
if ! grep -q "$CREDIT_CARD" "$TMP_DIR/consume-authorized.log"
then
    logerror "❌ the consumer with LOCAL_SECRET should see creditCard in clear: $CREDIT_CARD"
    exit 1
fi
log "✅ the authorized consumer sees creditCard in clear"

log "A consumer without the secret gets the record, with creditCard still encrypted (onFailure ERROR,NONE: NONE when reading)"
playground topic consume --topic payments --min-expected-messages 1 --timeout 60 > "$TMP_DIR/consume-unauthorized.log" 2>&1
cat "$TMP_DIR/consume-unauthorized.log"
if grep -q "$CREDIT_CARD" "$TMP_DIR/consume-unauthorized.log"
then
    logerror "❌ the consumer without LOCAL_SECRET should not see creditCard in clear"
    exit 1
fi
if ! grep -q '"amount"' "$TMP_DIR/consume-unauthorized.log"
then
    logerror "❌ the consumer without LOCAL_SECRET should still get the record (the fields that are not tagged PII in clear)"
    exit 1
fi
log "✅ the consumer without the secret gets the record, creditCard is ciphertext"

log "A consumer with another secret cannot decrypt it either"
playground topic consume --topic payments --min-expected-messages 1 --timeout 60 \
    --env "LOCAL_SECRET=$(openssl rand -base64 16)" > "$TMP_DIR/consume-wrong-secret.log" 2>&1
cat "$TMP_DIR/consume-wrong-secret.log"
if grep -q "$CREDIT_CARD" "$TMP_DIR/consume-wrong-secret.log"
then
    logerror "❌ the consumer with another LOCAL_SECRET should not see creditCard in clear"
    exit 1
fi
log "✅ a wrong secret does not decrypt creditCard"

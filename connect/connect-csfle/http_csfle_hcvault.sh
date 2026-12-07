#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "7.99.99"
then
    logwarn "client-side field level encryption (CSFLE) with Kafka and Schema Registry on Confluent Platform needs CP 8.0 or later"
    exit 111
fi

if [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "1.7.9"
then
    logwarn "minimal supported connector version is 1.7.10 for CP 8.0 (CSFLE needs 1.7.8 or later)"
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
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example configures the DEK Registry of Schema Registry with docker-compose.plaintext.csfle.hcvault.yml: plaintext environment only"
    exit 111
fi

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.csfle.hcvault.yml"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# the token of the KMS: with it a client can ask Vault to unwrap the data encryption key (DEK), without it
# it cannot. In production this is an AppRole (approle.role.id / approle.secret.id), not the root token
VAULT_KMS_TOKEN="playground-root-token"
CREDIT_CARD="4111-1111-1111-1111"

log "Enabling the transit secrets engine of HashiCorp Vault and creating the key encryption key (KEK) csfle-kek"
# the hashicorp/vault image is based on Alpine: no bash, --shell sh
playground container exec --container vault --shell sh --command "vault secrets enable transit"
playground container exec --container vault --shell sh --command "vault write -f transit/keys/csfle-kek"
log "The key material of csfle-kek never leaves Vault: the API only exposes the public metadata"
playground container exec --container vault --shell sh --command "vault read transit/keys/csfle-kek"

playground topic create --topic payments --nb-partitions 1

log "Data contract of payments-value: field creditCard tagged PII (confluent:tags), and an ENCRYPT rule on the PII tag with the HashiCorp Vault KMS (csfle/payment_encrypt_ruleset_hcvault.json)"
cat "${DIR}/csfle/payment_encrypt_ruleset_hcvault.json"
playground schema register --subject payments-value --schema "@${DIR}/csfle/payment_pii.avsc" --rule-set "@${DIR}/csfle/payment_encrypt_ruleset_hcvault.json"
schema_id=$(playground schema get --subject payments-value --version latest --json | jq -r '.[0].id')
if [ "$(playground schema get --subject payments-value --version latest --json | jq -r '.[0].ruleSet // empty')" == "" ]
then
    logerror "❌ Schema Registry dropped the rule set of payments-value: the resource extensions did not load"
    exit 1
fi

log "The producer encrypts creditCard before sending: it creates the KEK hcvault-kek1 in the DEK Registry and asks Vault to wrap a data encryption key (DEK)"
playground topic produce -t payments --nb-messages 1 --value "${DIR}/csfle/payment_pii.avsc" --value-schema-id "$schema_id" \
    --serializer-property "rule.executors._default_.param.token.id=$VAULT_KMS_TOKEN" \
    --forced-value "{\"id\": 1, \"amount\": 42.5, \"creditCard\": \"$CREDIT_CARD\"}"

log "A consumer WITHOUT the Vault token cannot unwrap the DEK: with onFailure ERROR,NONE (NONE when reading), creditCard stays encrypted"
playground topic consume --topic payments --min-expected-messages 1 --timeout 60 > "$TMP_DIR/consume-no-token.log" 2>&1
cat "$TMP_DIR/consume-no-token.log"
if grep -q "$CREDIT_CARD" "$TMP_DIR/consume-no-token.log"
then
    logerror "❌ a consumer without the Vault token should not be able to decrypt creditCard"
    exit 1
fi
log "✅ without the Vault token, creditCard is the ciphertext Vault wrapped"

log "The same consumer WITH the Vault token (rule.executors._default_.param.token.id) asks Vault to unwrap the DEK and gets creditCard in clear"
playground topic consume --topic payments --min-expected-messages 1 --timeout 60 \
    --deserializer-property "rule.executors._default_.param.token.id=$VAULT_KMS_TOKEN" > "$TMP_DIR/consume-token.log" 2>&1
cat "$TMP_DIR/consume-token.log"
if ! grep -q "$CREDIT_CARD" "$TMP_DIR/consume-token.log"
then
    logerror "❌ a consumer with the Vault token should decrypt creditCard ($CREDIT_CARD)"
    exit 1
fi
log "✅ with the Vault token, creditCard is in clear"

log "Set webserver to reply with 200"
playground tools http-server reset

log "Creating connector http-sink: csfle.enabled=true and the Vault token (value.converter.rule.executors._default_.param.token.id), it decrypts creditCard and posts to /decrypted"
playground connector create-or-update --connector http-sink << EOF
{
     "topics": "payments",
     "tasks.max": "1",
     "connector.class": "io.confluent.connect.http.HttpSinkConnector",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1",
     "reporter.bootstrap.servers": "broker:9092",
     "reporter.error.topic.name": "error-responses",
     "reporter.error.topic.replication.factor": 1,
     "reporter.result.topic.name": "success-responses",
     "reporter.result.topic.replication.factor": 1,
     "http.api.url": "http://httpserver:9006/decrypted",
     "request.body.format" : "json",
     "headers": "Content-Type: application/json",

     "csfle.enabled": "true",
     "value.converter": "io.confluent.connect.avro.AvroConverter",
     "value.converter.schema.registry.url": "http://schema-registry:8081",
     "value.converter.auto.register.schemas": "false",
     "value.converter.use.latest.version": "true",
     "value.converter.rule.executors._default_.param.token.id": "$VAULT_KMS_TOKEN"
}
EOF

log "Request posted by http-sink (with the Vault token)"
playground tools http-server requests --min-expected-requests 1 --grep "/decrypted" --full > "$TMP_DIR/decrypted.log"
cat "$TMP_DIR/decrypted.log"
if ! grep -q "$CREDIT_CARD" "$TMP_DIR/decrypted.log"
then
    logerror "❌ http-sink has the Vault token: creditCard should be in clear in the request ($CREDIT_CARD)"
    exit 1
fi
log "✅ http-sink asked Vault to unwrap the DEK and decrypted creditCard: it is in clear in the request"

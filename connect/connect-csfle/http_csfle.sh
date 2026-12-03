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
    logwarn "this example configures the DEK Registry of Schema Registry with docker-compose.plaintext.csfle.yml: plaintext environment only"
    exit 111
fi

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.csfle.yml"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# the local KMS: the key encryption key (KEK) is derived from this secret, which only the producer and the
# authorized consumers (here the connector http-sink) have (no cloud KMS, no credentials)
LOCAL_SECRET=$(openssl rand -base64 16)
CREDIT_CARD="4111-1111-1111-1111"

playground topic create --topic payments --nb-partitions 1

log "Data contract of payments-value: field creditCard tagged PII (confluent:tags), and an ENCRYPT rule on the PII tag with the local KMS (csfle/payment_encrypt_ruleset.json)"
cat "${DIR}/csfle/payment_encrypt_ruleset.json"
playground schema register --subject payments-value --schema "@${DIR}/csfle/payment_pii.avsc" --rule-set "@${DIR}/csfle/payment_encrypt_ruleset.json"
schema_id=$(playground schema get --subject payments-value --version latest --json | jq -r '.[0].id')
if [ "$(playground schema get --subject payments-value --version latest --json | jq -r '.[0].ruleSet // empty')" == "" ]
then
    logerror "❌ Schema Registry dropped the rule set of payments-value: the resource extensions did not load"
    exit 1
fi

log "The producer encrypts creditCard before sending: it creates the KEK local-kek1 and a data encryption key (DEK) in the DEK Registry"
playground topic produce -t payments --nb-messages 1 --value "${DIR}/csfle/payment_pii.avsc" --value-schema-id "$schema_id" \
    --env "LOCAL_SECRET=$LOCAL_SECRET" \
    --forced-value "{\"id\": 1, \"amount\": 42.5, \"creditCard\": \"$CREDIT_CARD\"}"

log "Set webserver to reply with 200"
playground tools http-server reset

# ⚠️ the order matters: the KMS client is cached in the JVM of the worker, per KEK url (local-kms://local-kek1-key):
# once a connector with the secret decrypted a record, the other connectors of the same worker decrypt too, even
# without the secret. So the connector without the secret runs first
log "Creating connector http-sink-no-kms-secret: csfle.enabled=true but no KMS secret, the rule cannot decrypt and, with onFailure ERROR,NONE (NONE when reading), creditCard is posted encrypted to /encrypted"
playground connector create-or-update --connector http-sink-no-kms-secret << EOF
{
     "topics": "payments",
     "tasks.max": "1",
     "connector.class": "io.confluent.connect.http.HttpSinkConnector",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1",
     "reporter.bootstrap.servers": "broker:9092",
     "reporter.error.topic.name": "error-responses-no-kms-secret",
     "reporter.error.topic.replication.factor": 1,
     "reporter.result.topic.name": "success-responses-no-kms-secret",
     "reporter.result.topic.replication.factor": 1,
     "http.api.url": "http://httpserver:9006/encrypted",
     "request.body.format" : "json",
     "headers": "Content-Type: application/json",

     "csfle.enabled": "true",
     "value.converter": "io.confluent.connect.avro.AvroConverter",
     "value.converter.schema.registry.url": "http://schema-registry:8081",
     "value.converter.auto.register.schemas": "false",
     "value.converter.use.latest.version": "true"
}
EOF

log "Request posted by http-sink-no-kms-secret (without the KMS secret)"
playground tools http-server requests --min-expected-requests 1 --grep "/encrypted" --full > "$TMP_DIR/encrypted.log"
cat "$TMP_DIR/encrypted.log"
if grep -q "$CREDIT_CARD" "$TMP_DIR/encrypted.log"
then
    logerror "❌ http-sink-no-kms-secret has no KMS secret: creditCard should not be in clear in the request"
    exit 1
fi
if ! grep -q '42.5' "$TMP_DIR/encrypted.log"
then
    logerror "❌ http-sink-no-kms-secret should still post the record (the fields that are not tagged PII in clear)"
    exit 1
fi
log "✅ http-sink-no-kms-secret posted the record with creditCard encrypted"

log "Creating connector http-sink: csfle.enabled=true and the KMS secret (value.converter.rule.executors._default_.param.secret), it decrypts creditCard and posts to /decrypted"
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
     "value.converter.rule.executors._default_.param.secret": "$LOCAL_SECRET"
}
EOF

log "Request posted by http-sink (with the KMS secret)"
playground tools http-server requests --min-expected-requests 1 --grep "/decrypted" --full > "$TMP_DIR/decrypted.log"
cat "$TMP_DIR/decrypted.log"
if ! grep -q "$CREDIT_CARD" "$TMP_DIR/decrypted.log"
then
    logerror "❌ http-sink has the KMS secret: creditCard should be in clear in the request ($CREDIT_CARD)"
    exit 1
fi
log "✅ http-sink decrypted creditCard: it is in clear in the request"

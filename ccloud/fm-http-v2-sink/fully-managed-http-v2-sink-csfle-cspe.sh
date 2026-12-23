#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

NGROK_AUTH_TOKEN=${NGROK_AUTH_TOKEN:-$1}

display_ngrok_warning

handle_aws_credentials

bootstrap_ccloud_environment

# CSFLE and CSPE with fully managed connectors need the Stream Governance Advanced package of the environment
sg_package=$(confluent environment describe "$ENVIRONMENT" -o json | jq -r '.stream_governance_package // empty')
if [ "$sg_package" != "ADVANCED" ]
then
    logwarn "client-side encryption (CSFLE, CSPE) needs the Stream Governance Advanced package: environment $ENVIRONMENT has ${sg_package:-no package}"
    logwarn "use an environment with the Advanced package: export ENVIRONMENT, CLUSTER_NAME, CLUSTER_CLOUD, CLUSTER_REGION, CLUSTER_CREDS (and SCHEMA_REGISTRY_CREDS)"
    exit 111
fi

SR_URL=$(grep '^export SCHEMA_REGISTRY_URL=' "$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/env.delta" | cut -d '"' -f 2)
SR_CREDS=$(grep '^export SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO=' "$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/env.delta" | cut -d '"' -f 2)
SR_CLUSTER_ID=$(confluent schema-registry cluster describe --environment "$ENVIRONMENT" -o json | jq -r '.cluster')
if [ -z "$SR_URL" ] || [ -z "$SR_CREDS" ] || [ -z "$SR_CLUSTER_ID" ]
then
    logerror "❌ could not get the Schema Registry url, credentials and cluster id of environment $ENVIRONMENT"
    exit 1
fi

# a fully managed connector can only decrypt with a key encryption key (KEK) shared with Confluent, in a cloud KMS
# (no local-kms, and no HashiCorp Vault for a shared KEK). The AWS KMS key is created once and reused by every run
# (about 1 USD a month): the script only adds the DEK Registry of each Schema Registry cluster to its key policy
KMS_ALIAS="alias/playground-csfle-${USER//[^a-zA-Z0-9_-]/}"
KEK_NAME="playground-csfle-${USER//[^a-zA-Z0-9_-]/}"
CSFLE_TOPIC="csfle-payments"
CSPE_TOPIC="cspe-payments"
CREDIT_CARD_CSFLE="4111-1111-1111-1111"
CREDIT_CARD_CSPE="5500-0000-0000-0004"
SERVICE_ACCOUNT_NAME="playground-csfle-${USER//[^a-zA-Z0-9_-]/}"

TMP_DIR=$(mktemp -d)

CONNECTOR_DECRYPT="HttpSinkV2_csfle_$USER"
CONNECTOR_NO_CSFLE="HttpSinkV2_no_csfle_$USER"
SA_SR_API_KEY=""

function cleanup_cloud_resources {
    set +e
    log "🧹 Deleting the connectors, topics and subjects created by this example (the KMS key, the KEK and the service account are reused by the next run)"
    playground connector delete --connector "$CONNECTOR_DECRYPT" > /dev/null 2>&1
    playground connector delete --connector "$CONNECTOR_NO_CSFLE" > /dev/null 2>&1
    for topic in "$CSFLE_TOPIC" "$CSPE_TOPIC"
    do
        playground topic delete --topic "$topic" > /dev/null 2>&1
        playground schema delete --subject "$topic-value" --permanent > /dev/null 2>&1
    done
    if [ -n "$SA_SR_API_KEY" ]
    then
        confluent api-key delete "$SA_SR_API_KEY" --force > /dev/null 2>&1
    fi
    rm -rf "$TMP_DIR"
}
trap cleanup_cloud_resources EXIT

log "🔑 AWS KMS key $KMS_ALIAS in $AWS_REGION, created once and reused"
KMS_KEY_ARN=$(aws kms describe-key --key-id "$KMS_ALIAS" --region "$AWS_REGION" --query 'KeyMetadata.Arn' --output text 2>/dev/null || true)
if [ -z "$KMS_KEY_ARN" ] || [ "$KMS_KEY_ARN" == "None" ]
then
    log "🆕 creating the AWS KMS key $KMS_ALIAS"
    KMS_KEY_ARN=$(aws kms create-key --region "$AWS_REGION" --description "kafka-docker-playground CSFLE KEK of $USER (reused by every run)" \
        --tags TagKey=cflt_managed_by,TagValue=user TagKey=cflt_managed_id,TagValue="$USER" \
        --query 'KeyMetadata.Arn' --output text)
    aws kms create-alias --region "$AWS_REGION" --alias-name "$KMS_ALIAS" --target-key-id "$KMS_KEY_ARN"
fi
log "🔑 KMS key: $KMS_KEY_ARN"

log "🤝 Granting the DEK Registry of Schema Registry $SR_CLUSTER_ID access to the key (the policy given by $SR_URL/dek-registry/v1/policy)"
# no playground command for the DEK Registry policy: one GET on the Schema Registry endpoint
curl -s --fail -u "$SR_CREDS" "$SR_URL/dek-registry/v1/policy" | jq -r '.policy' > "$TMP_DIR/dek-policy-statement.json"
aws kms get-key-policy --key-id "$KMS_KEY_ARN" --region "$AWS_REGION" --policy-name default --query Policy --output text > "$TMP_DIR/key-policy.json"
SID="Confluent DEK Registry $SR_CLUSTER_ID"
if jq -e --arg sid "$SID" '.Statement[] | select(.Sid == $sid)' "$TMP_DIR/key-policy.json" > /dev/null
then
    log "✅ the key policy already has the statement \"$SID\""
else
    # (aws runs in a container: the policy is passed inline, not as a file)
    # one statement per Schema Registry cluster: the statement is scoped by aws:PrincipalTag/TenantID = <lsrc id>
    jq --arg sid "$SID" --slurpfile st "$TMP_DIR/dek-policy-statement.json" '.Statement += [($st[0] + {Sid: $sid})]' \
        "$TMP_DIR/key-policy.json" > "$TMP_DIR/key-policy-new.json"
    aws kms put-key-policy --key-id "$KMS_KEY_ARN" --region "$AWS_REGION" --policy-name default --policy "$(cat "$TMP_DIR/key-policy-new.json")"
    log "✅ statement \"$SID\" added to the key policy"
fi

log "🔐 Shared KEK $KEK_NAME in the DEK Registry of $ENVIRONMENT"
if ! confluent schema-registry kek describe "$KEK_NAME" --environment "$ENVIRONMENT" > /dev/null 2>&1
then
    confluent schema-registry kek create "$KEK_NAME" --kms-type aws-kms --kms-key "$KMS_KEY_ARN" --shared --environment "$ENVIRONMENT" \
        --doc "kafka-docker-playground CSFLE example"
fi
confluent schema-registry kek describe "$KEK_NAME" --environment "$ENVIRONMENT"

log "👤 Service account $SERVICE_ACCOUNT_NAME for sr.service.account.id: DeveloperRead on the subjects and the KEK"
SERVICE_ACCOUNT_ID=$(confluent iam service-account list -o json | jq -r --arg n "$SERVICE_ACCOUNT_NAME" '.[] | select(.name == $n) | .id' | head -1)
if [ -z "$SERVICE_ACCOUNT_ID" ]
then
    SERVICE_ACCOUNT_ID=$(confluent iam service-account create "$SERVICE_ACCOUNT_NAME" --description "kafka-docker-playground CSFLE example ($USER)" -o json | jq -r '.id')
fi
set +e
for resource in "Subject:$CSFLE_TOPIC-value" "Subject:$CSPE_TOPIC-value" "Kek:$KEK_NAME"
do
    confluent iam rbac role-binding create --principal "User:$SERVICE_ACCOUNT_ID" --role DeveloperRead \
        --environment "$ENVIRONMENT" --schema-registry-cluster "$SR_CLUSTER_ID" --resource "$resource" > "$TMP_DIR/rb.log" 2>&1 \
        || grep -qi "already exists" "$TMP_DIR/rb.log" || { logwarn "role binding DeveloperRead on $resource:"; cat "$TMP_DIR/rb.log"; }
done
set -e

# a new role binding can take a few minutes to apply: wait until the service account itself can read the KEK,
# with a Schema Registry API key it owns, before a connector uses it
log "⏳ Waiting until the role bindings of $SERVICE_ACCOUNT_ID apply: GET /dek-registry/v1/keks/$KEK_NAME with an API key of the service account"
sa_sr_key_json=$(confluent api-key create --service-account "$SERVICE_ACCOUNT_ID" --resource "$SR_CLUSTER_ID" --environment "$ENVIRONMENT" $(ccloud_api_key_expires_at_flags) \
    --description "kafka-docker-playground CSFLE example, deleted at the end of the run" -o json)
SA_SR_API_KEY=$(echo "$sa_sr_key_json" | jq -r '.api_key')
SA_SR_API_SECRET=$(echo "$sa_sr_key_json" | jq -r '.api_secret')
MAX_WAIT=600
CUR_WAIT=0
http_code=""
while [ "$http_code" != "200" ]
do
    http_code=$(curl -s -o "$TMP_DIR/kek.json" -w "%{http_code}" -u "$SA_SR_API_KEY:$SA_SR_API_SECRET" "$SR_URL/dek-registry/v1/keks/$KEK_NAME" || true)
    if [ "$http_code" == "200" ]
    then
        break
    fi
    sleep 15
    CUR_WAIT=$(( CUR_WAIT + 15 ))
    if [ $CUR_WAIT -ge $MAX_WAIT ]
    then
        logerror "❌ after $MAX_WAIT seconds, $SERVICE_ACCOUNT_ID still cannot read the KEK $KEK_NAME (HTTP $http_code):"
        cat "$TMP_DIR/kek.json"
        exit 1
    fi
done
log "✅ $SERVICE_ACCOUNT_ID can read the KEK $KEK_NAME (after $CUR_WAIT seconds)"

log "🏷️ Tag PII for schema fields (it may already exist in the environment)"
set +e
playground topic tag create --tag PII --description "Personally identifiable information" --entity-types sr_field > /dev/null 2>&1
set -e

docker compose -f docker-compose.noauth.yml build
docker compose -f docker-compose.noauth.yml down -v --remove-orphans
docker compose -f docker-compose.noauth.yml up -d --quiet-pull

sleep 5

get_ngrok_url

playground tools http-server reset

set +e
playground connector delete --connector "$CONNECTOR_DECRYPT" > /dev/null 2>&1
playground connector delete --connector "$CONNECTOR_NO_CSFLE" > /dev/null 2>&1
for topic in "$CSFLE_TOPIC" "$CSPE_TOPIC"
do
    playground topic delete --topic "$topic" > /dev/null 2>&1
    playground schema delete --subject "$topic-value" --permanent > /dev/null 2>&1
done
sleep 3
set -e
playground topic create --topic "$CSFLE_TOPIC" --nb-partitions 1
playground topic create --topic "$CSPE_TOPIC" --nb-partitions 1

# the rule sets of the HTTP Sink self-managed examples, with the shared KEK in AWS KMS instead of the local KMS
jq --arg kek "$KEK_NAME" --arg key "$KMS_KEY_ARN" '.domainRules[0].params = {"encrypt.kek.name": $kek, "encrypt.kms.key.id": $key, "encrypt.kms.type": "aws-kms"}' \
    "${DIR}/../../connect/connect-csfle/csfle/payment_encrypt_ruleset.json" > "$TMP_DIR/csfle-ruleset.json"
jq --arg kek "$KEK_NAME" --arg key "$KMS_KEY_ARN" '.encodingRules[0].params = {"encrypt.kek.name": $kek, "encrypt.kms.key.id": $key, "encrypt.kms.type": "aws-kms"}' \
    "${DIR}/../../connect/connect-csfle/csfle/payment_encrypt_payload_ruleset.json" > "$TMP_DIR/cspe-ruleset.json"

log "📜 CSFLE: subject $CSFLE_TOPIC-value, field creditCard tagged PII and an ENCRYPT rule with the shared KEK $KEK_NAME"
cat "$TMP_DIR/csfle-ruleset.json"
playground schema register --subject "$CSFLE_TOPIC-value" --schema "@${DIR}/../../connect/connect-csfle/csfle/payment_pii.avsc" --rule-set "@$TMP_DIR/csfle-ruleset.json"
csfle_schema_id=$(playground schema get --subject "$CSFLE_TOPIC-value" --version latest --json | jq -r '.[0].id')

log "📦 CSPE: subject $CSPE_TOPIC-value, an ENCRYPT_PAYLOAD encoding rule with the shared KEK $KEK_NAME"
cat "$TMP_DIR/cspe-ruleset.json"
playground schema register --subject "$CSPE_TOPIC-value" --schema "@${DIR}/../../connect/connect-csfle/csfle/payment.avsc" --rule-set "@$TMP_DIR/cspe-ruleset.json"
cspe_schema_id=$(playground schema get --subject "$CSPE_TOPIC-value" --version latest --json | jq -r '.[0].id')

log "📤 The producer encrypts creditCard (CSFLE) and the whole payload (CSPE): the DEK Registry creates the data encryption keys with the shared KEK"
playground topic produce -t "$CSFLE_TOPIC" --nb-messages 1 --value "${DIR}/../../connect/connect-csfle/csfle/payment_pii.avsc" --value-schema-id "$csfle_schema_id" \
    --forced-value "{\"id\": 1, \"amount\": 42.5, \"creditCard\": \"$CREDIT_CARD_CSFLE\"}"
playground topic produce -t "$CSPE_TOPIC" --nb-messages 1 --value "${DIR}/../../connect/connect-csfle/csfle/payment.avsc" --value-schema-id "$cspe_schema_id" \
    --forced-value "{\"id\": 2, \"amount\": 12.5, \"creditCard\": \"$CREDIT_CARD_CSPE\"}"

# HttpSinkV2, not HttpSink: the fully managed HttpSink (v1) does not support CSFLE / CSPE. With the csfle.* settings, it reads
# the KEK with the internal service account _ConnectSR.SINK.<lsrc id> and fails with "User is denied operation Read on Kek: <name>; error code: 40301"
log "Creating fully managed connector $CONNECTOR_DECRYPT: csfle.enabled=true and sr.service.account.id, it decrypts both topics and posts to /decrypted"
playground connector create-or-update --connector "$CONNECTOR_DECRYPT" << EOF
{
  "connector.class": "HttpSinkV2",
  "name": "$CONNECTOR_DECRYPT",
  "kafka.auth.mode": "KAFKA_API_KEY",
  "kafka.api.key": "$CLOUD_KEY",
  "kafka.api.secret": "$CLOUD_SECRET",
  "topics": "$CSFLE_TOPIC,$CSPE_TOPIC",
  "input.data.format": "AVRO",
  "http.api.base.url": "http://$NGROK_HOSTNAME:$NGROK_PORT",
  "behavior.on.error": "FAIL",
  "apis.num": "1",
  "api1.http.api.path": "/decrypted",
  "api1.topics": "$CSFLE_TOPIC,$CSPE_TOPIC",
  "api1.request.body.format" : "JSON",
  "api1.test.api": "false",
  "tasks.max" : "1",

  "csfle.enabled": "true",
  "sr.service.account.id": "$SERVICE_ACCOUNT_ID",
  "csfle.onFailure": "ERROR"
}
EOF
wait_for_ccloud_connector_up "$CONNECTOR_DECRYPT" 180

log "Creating fully managed connector $CONNECTOR_NO_CSFLE: no csfle.enabled, it posts creditCard of $CSFLE_TOPIC encrypted to /encrypted"
playground connector create-or-update --connector "$CONNECTOR_NO_CSFLE" << EOF
{
  "connector.class": "HttpSinkV2",
  "name": "$CONNECTOR_NO_CSFLE",
  "kafka.auth.mode": "KAFKA_API_KEY",
  "kafka.api.key": "$CLOUD_KEY",
  "kafka.api.secret": "$CLOUD_SECRET",
  "topics": "$CSFLE_TOPIC",
  "input.data.format": "AVRO",
  "http.api.base.url": "http://$NGROK_HOSTNAME:$NGROK_PORT",
  "behavior.on.error": "FAIL",
  "apis.num": "1",
  "api1.http.api.path": "/encrypted",
  "api1.topics": "$CSFLE_TOPIC",
  "api1.request.body.format" : "JSON",
  "api1.test.api": "false",
  "tasks.max" : "1"
}
EOF
wait_for_ccloud_connector_up "$CONNECTOR_NO_CSFLE" 180

log "CSFLE: request posted by $CONNECTOR_DECRYPT"
playground tools http-server requests --min-expected-requests 1 --grep "$CREDIT_CARD_CSFLE" --full --max-wait 180 > "$TMP_DIR/csfle-decrypted.log" || true
cat "$TMP_DIR/csfle-decrypted.log"
if ! grep -q "/decrypted.*" "$TMP_DIR/csfle-decrypted.log" || ! grep -q "$CREDIT_CARD_CSFLE" "$TMP_DIR/csfle-decrypted.log"
then
    logerror "❌ $CONNECTOR_DECRYPT should post creditCard of $CSFLE_TOPIC in clear ($CREDIT_CARD_CSFLE)"
    playground connector status --connector "$CONNECTOR_DECRYPT"
    exit 1
fi
log "✅ CSFLE: $CONNECTOR_DECRYPT decrypted creditCard"

log "CSPE: request posted by $CONNECTOR_DECRYPT"
playground tools http-server requests --min-expected-requests 1 --grep "$CREDIT_CARD_CSPE" --full --max-wait 180 > "$TMP_DIR/cspe-decrypted.log" || true
cat "$TMP_DIR/cspe-decrypted.log"
if ! grep -q "$CREDIT_CARD_CSPE" "$TMP_DIR/cspe-decrypted.log"
then
    logerror "❌ $CONNECTOR_DECRYPT should decrypt the payload of $CSPE_TOPIC ($CREDIT_CARD_CSPE)"
    playground connector status --connector "$CONNECTOR_DECRYPT"
    exit 1
fi
log "✅ CSPE: $CONNECTOR_DECRYPT decrypted the whole payload"

log "Request posted by $CONNECTOR_NO_CSFLE (csfle.enabled not set)"
playground tools http-server requests --min-expected-requests 1 --grep "/encrypted" --full --max-wait 180 > "$TMP_DIR/encrypted.log"
cat "$TMP_DIR/encrypted.log"
if grep -q "$CREDIT_CARD_CSFLE" "$TMP_DIR/encrypted.log"
then
    logerror "❌ $CONNECTOR_NO_CSFLE has no csfle.enabled: creditCard should not be in clear"
    exit 1
fi
log "✅ $CONNECTOR_NO_CSFLE posted creditCard encrypted"

log "Do you want to delete the fully managed connectors?"
check_if_continue

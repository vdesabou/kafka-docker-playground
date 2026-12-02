#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# "Confluent Gateway is now available as an add-on to Confluent Platform 8.4" (Confluent Platform 8.4 release notes)
if ! version_gt $TAG_BASE "8.3.99"
then
    logwarn "Confluent Gateway is an add-on to Confluent Platform 8.4 or later"
    exit 111
fi

# always the mdc-plaintext environment (CI exports PLAYGROUND_ENVIRONMENT=plaintext for every test): this script only
# uses its us cluster, the compose override and the gateway configuration are shared with confluent-gateway-switchover.sh
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]] || [[ "$PLAYGROUND_ENVIRONMENT" == "ccloud" ]]
then
    logwarn "this example runs Confluent Gateway in docker in front of the clusters of the mdc-plaintext environment"
    exit 111
fi

export CONFLUENT_GATEWAY_TAG=${CONFLUENT_GATEWAY_TAG:-1.4.0}

playground start-environment --environment mdc-plaintext --docker-compose-override-file "${PWD}/docker-compose.mdc-plaintext.yml"

# route auth-swap-route: clients authenticate to the gateway with SASL/PLAIN (users of gateway/gw-users.conf), the
# gateway authenticates to the cluster with clusterAuth none (broker-us is PLAINTEXT)
GATEWAY_BOOTSTRAP="gateway:29092"
# the SASL/PLAIN login of alice to the gateway (the same as client/alice.properties, for --producer-property / --consumer-property)
ALICE_JAAS='sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username="alice" password="alice-secret";'
ALICE_WRONG_JAAS='sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username="alice" password="wrong-secret";'
TOPIC="gw-secure"

log "⏳ Waiting for the route auth-swap-route of Confluent Gateway"
playground container logs -c gateway --wait-for-log "gateway=auth-swap-route-route, upstream=.broker-us:9092" --max-wait 180

log "Create topic $TOPIC in the us cluster"
playground topic create --cluster us --topic $TOPIC --nb-partitions 1

log "🔑 alice (alice-secret) lists the topics through the gateway ($GATEWAY_BOOTSTRAP, SASL_PLAINTEXT, PLAIN)"
output=$(playground container exec -c connect-us --command "timeout 60 kafka-topics --bootstrap-server ${GATEWAY_BOOTSTRAP} --command-config /tmp/gateway-client/alice.properties --list 2>&1" || true)
if ! echo "$output" | grep -qx "$TOPIC"
then
    logerror "❌ alice could not list topic $TOPIC through the gateway:"
    echo "$output"
    exit 1
fi
log "✅ alice sees topic $TOPIC through the gateway"

log "📤 alice produces 10 records auth-swap-* through the gateway"
playground topic produce --cluster us --topic "$TOPIC" --nb-messages 10 --value "auth-swap-%g" \
    --bootstrap-server "$GATEWAY_BOOTSTRAP" \
    --producer-property security.protocol=SASL_PLAINTEXT --producer-property sasl.mechanism=PLAIN \
    --producer-property "$ALICE_JAAS" --producer-property acks=all

log "🔎 The records landed in the us cluster (read directly from broker-us, without credentials)"
nb=""
for i in $(seq 1 12)
do
    nb=$(playground topic consume --cluster us --topic $TOPIC --grep "auth-swap" --count 2>/dev/null | tail -1)
    if [ "$nb" == "10" ]
    then
        break
    fi
    sleep 5
done
if [ "$nb" != "10" ]
then
    logerror "❌ expected 10 records auth-swap-* in topic $TOPIC of the us cluster, found ${nb:-none}"
    exit 1
fi
log "✅ 10 records auth-swap-* in topic $TOPIC of the us cluster"

log "📥 alice consumes them back through the gateway"
nb=$(playground topic consume --cluster us --topic "$TOPIC" --bootstrap-server "$GATEWAY_BOOTSTRAP" \
    --consumer-property security.protocol=SASL_PLAINTEXT --consumer-property sasl.mechanism=PLAIN \
    --consumer-property "$ALICE_JAAS" --grep "auth-swap" --count 2>/dev/null | tail -1 || true)
if [ "$nb" != "10" ]
then
    logerror "❌ alice expected 10 records through the gateway, got ${nb:-none}"
    exit 1
fi
log "✅ alice consumed 10 records through the gateway"

log "🚫 alice with a wrong password (wrong-secret) lists the topics through the gateway: refused"
output=$(playground container exec -c connect-us --command "timeout 90 kafka-topics --bootstrap-server ${GATEWAY_BOOTSTRAP} --command-config /tmp/gateway-client/alice-wrong-password.properties --list 2>&1" || true)
if echo "$output" | grep -qx "$TOPIC"
then
    logerror "❌ the gateway accepted a wrong password: topic $TOPIC is listed"
    exit 1
fi
if ! echo "$output" | grep -qiE "SaslAuthenticationException|Authentication failed"
then
    logerror "❌ expected an authentication error for the wrong password, got:"
    echo "$output"
    exit 1
fi
log "✅ wrong password refused by the gateway:"
echo "$output" | grep -iE "SaslAuthenticationException|Authentication failed" | head -1

log "🚫 alice with a wrong password produces 1 record: refused, nothing lands in the cluster"
playground topic produce --cluster us --topic "$TOPIC" --nb-messages 1 --value "wrong-password-record" \
    --bootstrap-server "$GATEWAY_BOOTSTRAP" \
    --producer-property security.protocol=SASL_PLAINTEXT --producer-property sasl.mechanism=PLAIN \
    --producer-property "$ALICE_WRONG_JAAS" --producer-property max.block.ms=15000 > /dev/null 2>&1 || true
nb=$(playground topic consume --cluster us --topic $TOPIC --grep "wrong-password-record" --count 2>/dev/null | tail -1)
if [ "$nb" != "0" ]
then
    logerror "❌ expected no record wrong-password-record in topic $TOPIC of the us cluster, found ${nb:-none}"
    exit 1
fi
log "✅ no record from the refused client in topic $TOPIC of the us cluster"

#!/bin/bash
set -e


DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# MQTT Proxy was removed in CP 8.0: with CP 8+ brokers, run its last release (7.9.x clients talk to CP 8 brokers)
if version_gt $TAG_BASE "7.9.99"
then
    export MQTT_PROXY_TAG=${MQTT_PROXY_TAG:-"7.9.11"}
    logwarn "MQTT Proxy is not part of CP 8+ (https://docs.confluent.io/platform/current/kafka-mqtt/intro.html): using cp-kafka-mqtt ${MQTT_PROXY_TAG} with CP ${TAG} brokers"
else
    export MQTT_PROXY_TAG=${MQTT_PROXY_TAG:-"${TAG}"}
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.sasl.plaintext.yml"

log "Wait for MQTT Proxy to be started"
playground container logs --container mqtt-proxy --wait-for-log "Kafka-MQTT started" --max-wait 120

log "Verify that a wrong password is rejected"
set +e
playground container exec --container mosquitto --command 'mosquitto_pub -h mqtt-proxy -p 1883 -u thisismyusername -P wrongpassword -t "car/engine/temperature" -q 2 -m "wrong"' --shell sh
ret=$?
set -e
if [ $ret -eq 0 ]
then
    logerror "❌ the message was accepted with a wrong password"
    exit 1
fi
log "✅ the message was refused with a wrong password"

log "Send message to MQTT in car/engine/temperature topic"
playground container exec --container mosquitto --command 'mosquitto_pub -h mqtt-proxy -p 1883 -u thisismyusername -P thisismypass -t "car/engine/temperature" -q 2 -m "190F"' --shell sh

log "Verify we have received the data in temperature topic (only the message sent with the right password)"
playground topic consume --topic temperature --min-expected-messages 1 --timeout 60 --grep "190F"

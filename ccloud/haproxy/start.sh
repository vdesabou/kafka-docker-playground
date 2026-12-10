#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

bootstrap_ccloud_environment

NB_MESSAGES=10
TOPIC=haproxy_$TAG
# pkc-xxxxx.<region>.<cloud>.confluent.cloud:9092 -> host only, same for the Schema Registry URL
BOOTSTRAP_HOST=${BOOTSTRAP_SERVERS%%:*}
SCHEMA_REGISTRY_HOST=${SCHEMA_REGISTRY_URL#https://}
SCHEMA_REGISTRY_HOST=${SCHEMA_REGISTRY_HOST%%/*}
# Kafka REST API of the cluster (https://pkc-xxxxx.<region>.<cloud>.confluent.cloud:443), bootstrap_ccloud_environment selected the cluster
cluster_json=$(confluent kafka cluster describe -o json)
CLUSTER_ID=$(echo "$cluster_json" | jq -r .id)
REST_ENDPOINT=$(echo "$cluster_json" | jq -r .rest_endpoint)
REST_HOST=${REST_ENDPOINT#https://}
REST_HOST=${REST_HOST%%[:/]*}

# kcat in the client container, the API key and secret are passed as environment variables (not on the command line)
function client_kcat {
    docker exec -i -e BOOTSTRAP_SERVERS="$BOOTSTRAP_SERVERS" -e CLOUD_KEY="$CLOUD_KEY" -e CLOUD_SECRET="$CLOUD_SECRET" haproxy-client bash -c \
        'kcat -b "$BOOTSTRAP_SERVERS" -X security.protocol=SASL_SSL -X sasl.mechanisms=PLAIN -X sasl.username="$CLOUD_KEY" -X sasl.password="$CLOUD_SECRET" -X ssl.ca.location=/etc/ssl/certs/ca-certificates.crt "$@"' kcat "$@"
}

function client_curl_schema_registry {
    docker exec -i -e SCHEMA_REGISTRY_URL="$SCHEMA_REGISTRY_URL" -e SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO="$SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO" haproxy-client bash -c \
        'curl -sS --fail --max-time 10 -u "$SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO" "$SCHEMA_REGISTRY_URL/subjects"'
}

function client_curl_kafka_rest {
    docker exec -i -e URL="$REST_ENDPOINT/kafka/v3/clusters/$CLUSTER_ID/topics/$TOPIC" -e CLOUD_KEY="$CLOUD_KEY" -e CLOUD_SECRET="$CLOUD_SECRET" haproxy-client bash -c \
        'curl -sS --fail --max-time 10 -u "$CLOUD_KEY:$CLOUD_SECRET" "$URL"' | jq -r '"topic \(.topic_name): \(.partitions_count) partitions"'
}

function add_to_client_hosts {
    docker exec -i -e HAPROXY_IP="$HAPROXY_IP" -e NAME="$1" haproxy-client bash -c 'echo "$HAPROXY_IP $NAME" >> /etc/hosts'
}

function cleanup_cloud_resources {
    set +e
    log "Deleting topic $TOPIC"
    playground topic delete --topic $TOPIC
    set -e
}
trap cleanup_cloud_resources EXIT

log "Creating topic $TOPIC in Confluent Cloud"
set +e
playground topic delete --topic $TOPIC > /dev/null 2>&1
sleep 3
set -e
playground topic create --topic $TOPIC

log "Starting containers haproxy (SNI passthrough, $DIR/haproxy/haproxy.cfg) and haproxy-client"
docker compose -f "${DIR}/docker-compose.yml" down -v --remove-orphans > /dev/null 2>&1 || true
docker compose -f "${DIR}/docker-compose.yml" build -q
docker compose -f "${DIR}/docker-compose.yml" up -d --quiet-pull
HAPROXY_IP=$(container_to_ip haproxy)
log "HAProxy IP address is $HAPROXY_IP"

log "Blocking the direct route from haproxy-client: TCP 9092 and 443 are rejected unless the destination is HAProxy"
for port in 9092 443
do
    docker exec -i -e HAPROXY_IP="$HAPROXY_IP" -e PORT="$port" haproxy-client bash -c \
        'iptables -A OUTPUT -p tcp --dport "$PORT" ! -d "$HAPROXY_IP" -j REJECT --reject-with tcp-reset'
done
docker exec -i haproxy-client iptables -S OUTPUT

log "Verifying that the cluster is no longer reachable directly, as expected"
if client_kcat -L -m 10 > /dev/null 2>&1
then
    logerror "❌ the cluster is still reachable without HAProxy, the iptables rules did not apply"
    exit 1
fi
log "✅ kcat cannot reach $BOOTSTRAP_SERVERS directly"
if client_curl_schema_registry > /dev/null 2>&1
then
    logerror "❌ Schema Registry is still reachable without HAProxy, the iptables rules did not apply"
    exit 1
fi
log "✅ curl cannot reach $SCHEMA_REGISTRY_URL directly"

# in a real network, this is a private DNS zone with a wildcard record (*.<region>.<cloud>.confluent.cloud) pointing to the proxy
log "Resolving the bootstrap server and Schema Registry to HAProxy in /etc/hosts of haproxy-client"
add_to_client_hosts "$BOOTSTRAP_HOST"
add_to_client_hosts "$SCHEMA_REGISTRY_HOST"
if [ "$REST_HOST" != "$BOOTSTRAP_HOST" ]
then
    add_to_client_hosts "$REST_HOST"
fi

log "Getting the broker host names from the metadata, through HAProxy (bootstrap server only)"
brokers=$(client_kcat -L -m 30 | awk '/ at .*:9092/ {split($4, a, ":"); print a[1]}' | sort -u)
nb_brokers=$(echo "$brokers" | grep -c . || true)
if [ "$nb_brokers" -eq 0 ]
then
    logerror "❌ no broker found in the metadata returned through HAProxy"
    exit 1
fi
log "✅ $nb_brokers brokers found in the metadata, resolving them to HAProxy too"
for broker in $brokers
do
    add_to_client_hosts "$broker"
done
docker exec -i haproxy-client cat /etc/hosts

log "Verifying TCP and TLS through HAProxy with nc and openssl (the certificate is the one of Confluent Cloud: no TLS termination)"
docker exec -i -e BOOTSTRAP_HOST="$BOOTSTRAP_HOST" haproxy-client bash -c 'nc -zv -w 5 "$BOOTSTRAP_HOST" 9092'
docker exec -i -e BOOTSTRAP_HOST="$BOOTSTRAP_HOST" haproxy-client bash -c \
    'echo QUIT | openssl s_client -connect "$BOOTSTRAP_HOST:9092" -servername "$BOOTSTRAP_HOST" -verify_return_error 2>/dev/null | grep -E "^subject=|Verify return code"'

log "Verifying that HAProxy refuses a name outside .confluent.cloud (not an open proxy)"
if docker exec -i -e HAPROXY_IP="$HAPROXY_IP" haproxy-client bash -c 'echo QUIT | timeout 10 openssl s_client -connect "$HAPROXY_IP:443" -servername www.example.com > /dev/null 2>&1'
then
    logerror "❌ HAProxy forwarded a TLS connection for www.example.com"
    exit 1
fi
log "✅ TLS connection for www.example.com rejected by HAProxy"

log "Producing $NB_MESSAGES records to $TOPIC through HAProxy"
seq -f "message %g" 1 $NB_MESSAGES | client_kcat -P -t $TOPIC

log "Consuming them back through HAProxy"
nb_consumed=$(client_kcat -C -t $TOPIC -o beginning -c $NB_MESSAGES -e -q | grep -c "^message " || true)
if [ "$nb_consumed" -ne "$NB_MESSAGES" ]
then
    logerror "❌ consumed $nb_consumed records through HAProxy, expected $NB_MESSAGES"
    exit 1
fi
log "✅ consumed $nb_consumed records through HAProxy"

log "Verifying the Kafka REST API of the cluster ($REST_ENDPOINT) through HAProxy: GET topic $TOPIC"
client_curl_kafka_rest

log "Verifying Schema Registry through HAProxy"
subjects=$(client_curl_schema_registry)
log "✅ Schema Registry answered through HAProxy: $(echo "$subjects" | jq length) subjects"

log "Connections forwarded by HAProxy (frontend, backend, bytes)"
playground container logs --container haproxy --grep "sni_passthrough" --no-follow | tail -10

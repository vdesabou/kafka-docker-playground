#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "7.9.99"
then
  logwarn "This example uses the KRaft StandardAuthorizer of CP 8+"
  exit 111
fi

# mTLS with one identity per connector: the worker authenticates with its own certificate (User:connect), and a
# sink connector consumes with another certificate (User:orders-sink) through consumer.override.ssl.keystore.*.
# The ACLs of the connector are then on its own principal, on the topic and on its consumer group connect-<name>

# created before the environment, so that docker does not create the mounted folder as root
mkdir -p "${DIR}/security"

playground start-environment --environment 2way-ssl --docker-compose-override-file "${PWD}/docker-compose.2way-ssl.yml"

# the CA of the environment is created by its start: the certificate of the connector is created after it, with the
# script of other/mtls-principal-mapping (a key pair for a distinguished name, signed by the CA of the environment)
log "🔐 certificate orders-sink: CN=orders-sink,OU=TEST,O=CONFLUENT,L=PaloAlto,ST=Ca,C=US, signed by the CA of the environment"
docker run --quiet --rm -u0 -v "${DIR}/../../environment/2way-ssl/security:/ca:ro" -v "${DIR}/security:/out" \
  -v "${DIR}/../mtls-principal-mapping/create-client-cert.bash:/create-client-cert.bash:ro" "${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG}" \
  bash -c 'bash /create-client-cert.bash "$1" "$2" && chown -R "$3" /out' _ orders-sink "CN=orders-sink,OU=TEST,O=CONFLUENT,L=PaloAlto,ST=Ca,C=US" "$(id -u):$(id -g)" > /tmp/connect-per-connector-mtls-cert.log 2>&1 \
  || { cat /tmp/connect-per-connector-mtls-cert.log; logerror "❌ could not create the certificate orders-sink"; exit 1; }

# raw kafka-acls on purpose: 'playground rbac acl' needs an RBAC environment, and this is what a customer runs
function kafka_acls () {
  playground container exec -c broker --command "kafka-acls --bootstrap-server broker:9092 --command-config /etc/kafka/secrets/client_without_interceptors.config $*"
}

function create_sink () {
  playground connector create-or-update --connector orders-sink "$@" << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "orders",
     "file": "/tmp/orders.txt",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",

     "consumer.override.ssl.keystore.location": "/etc/kafka/app-secrets/kafka.orders-sink.keystore.jks",
     "consumer.override.ssl.keystore.password": "confluent",
     "consumer.override.ssl.key.password": "confluent"
}
EOF
}

playground topic create --topic orders
log "Sending 5 records to topic orders (as client, a super user)"
playground topic produce -t orders --nb-messages 5 << 'EOF'
order %g
EOF

log "1️⃣ connector.client.config.override.policy=Principal: consumer.override.ssl.keystore.* is refused"
set +e
create_sink --no-wait > /tmp/connect-per-connector-mtls-principal.log 2>&1
rc=$?
set -e
grep -iE "override|policy|not allowed" /tmp/connect-per-connector-mtls-principal.log | head -5 || true
if [ $rc -eq 0 ]
then
  cat /tmp/connect-per-connector-mtls-principal.log
  logerror "❌ the Principal policy should refuse consumer.override.ssl.keystore.location"
  exit 1
fi
log "✅ refused by the Principal policy (only sasl.jaas.config, sasl.mechanism and security.protocol can be overridden)"

log "2️⃣ connector.client.config.override.policy=All (worker recreated), no ACL for User:orders-sink yet"
playground container set-environment-variables -c connect --env "CONNECT_CONNECTOR_CLIENT_CONFIG_OVERRIDE_POLICY: All"
create_sink --no-wait

# the authorizer logs the principal of each denied request: the connector authenticates as User:orders-sink,
# not as the worker (User:connect, a super user, would have been allowed)
denied=""
for i in $(seq 1 12)
do
  denied=$(playground container logs -c broker --grep "Principal = User:orders-sink is Denied" --no-follow --tail 5000 2>&1 | grep "Principal = User:orders-sink" | tail -1)
  if [ -n "$denied" ]
  then
    break
  fi
  sleep 5
done
if [ -z "$denied" ]
then
  logerror "❌ the broker should have denied a request of User:orders-sink"
  exit 1
fi
echo "$denied"
log "✅ the connector authenticates with its own certificate: User:orders-sink is denied without ACLs"
playground connector status --connector orders-sink || true

log "3️⃣ ACL on the topic only: the sink also needs READ on its consumer group, named connect-<connector name>"
kafka_acls --add --allow-principal User:orders-sink --operation READ --operation DESCRIBE --topic orders
# the task error moves from TopicAuthorizationException to GroupAuthorizationException (the broker log already has
# denied FindCoordinator requests on the group from step 2: the consumer looks for its coordinator first)
group_denied=0
for i in $(seq 1 12)
do
  playground connector restart --connector orders-sink > /dev/null 2>&1 || true
  sleep 5
  if playground connector status --connector orders-sink 2>&1 | grep -q "GroupAuthorizationException"
  then
    group_denied=1
    break
  fi
done
playground connector status --connector orders-sink || true
if [ $group_denied -eq 0 ]
then
  logerror "❌ the task should fail with GroupAuthorizationException on group connect-orders-sink"
  exit 1
fi
log "✅ GroupAuthorizationException: Not authorized to access group: connect-orders-sink"

log "4️⃣ ACL on the consumer group connect-orders-sink"
kafka_acls --add --allow-principal User:orders-sink --operation READ --group connect-orders-sink

# ACLs reach the broker through the metadata log: restart the failed task until the records land in the file
for i in $(seq 1 12)
do
  playground connector restart --connector orders-sink > /dev/null 2>&1 || true
  sleep 5
  nb=$(playground container exec -c connect --command "cat /tmp/orders.txt 2>/dev/null | wc -l" 2>/dev/null | tr -d ' \r' | tail -1)
  if [ "${nb:-0}" -ge 5 ]
  then
    break
  fi
done
playground container exec -c connect --command "cat /tmp/orders.txt"
if [ "${nb:-0}" -lt 5 ]
then
  playground connector status --connector orders-sink || true
  logerror "❌ the 5 records should be in /tmp/orders.txt"
  exit 1
fi
log "✅ with the ACLs on its own principal, orders-sink consumed the 5 records"
playground connector status --connector orders-sink

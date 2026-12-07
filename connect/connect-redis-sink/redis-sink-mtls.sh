#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "0.0.6"
then
     logwarn "minimal supported connector version is 0.0.7 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     # the CFK environment skips folder mounts of extra services: the security folder never reaches the redis pod
     logwarn "this test is not supported with cfk"
     exit 111
fi

log "Generating a CA, a server certificate for redis and a keystore / truststore for connect"
mkdir -p ../../connect/connect-redis-sink/security
cd ../../connect/connect-redis-sink/security
playground tools cert create --output-folder "$PWD" --container connect --container redis
# redis-server reads PEM files: certificate, and the private key without the "Bag Attributes" lines
cp redis.certificate.pem redis.crt
sed -n '/-----BEGIN/,/-----END/p' redis.key > redis-server.key
# client certificate and key used by redis-cli in the redis container to check the data
sed -n '/-----BEGIN/,/-----END/p' connect.key > connect-client.key
chmod 644 redis.crt redis-server.key connect.certificate.pem connect-client.key snakeoil-ca-1.crt kafka.connect.keystore.jks kafka.connect.truststore.jks
cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.mtls.yml"

# redis-cli over TLS with a client certificate, as the default user
REDIS_CLI="redis-cli --tls --cacert /tls/snakeoil-ca-1.crt --cert /tls/connect.certificate.pem --key /tls/connect-client.key -h redis --no-auth-warning -a redis-secret"

log "Checking that redis presents the certificate signed by our CA, and refuses a client without certificate"
openssl s_client -connect localhost:6379 -servername redis -CAfile ../../connect/connect-redis-sink/security/snakeoil-ca-1.crt < /dev/null 2>/dev/null | grep -E "subject=|Verify return code"
set +e
playground container exec --container redis --command "redis-cli --tls --cacert /tls/snakeoil-ca-1.crt -h redis --no-auth-warning -a redis-secret PING" 2>&1 | grep -v '^\s*$' | tail -2
set -e
playground container exec --container redis --command "$REDIS_CLI PING"

log "Sending messages to topic users"
playground topic produce -t users --nb-messages 3 --key "key1" << 'EOF'
value%g
EOF

log "Creating Redis sink connector (TLS with a client certificate, password of the default user)"
playground connector create-or-update --connector redis-sink-mtls  << EOF
{
     "connector.class": "com.github.jcustenborder.kafka.connect.redis.RedisSinkConnector",
     "redis.hosts": "redis:6379",
     "redis.ssl.enabled": "true",
     "redis.ssl.truststore.path": "/tmp/truststore.jks",
     "redis.ssl.truststore.password": "confluent",
     "redis.ssl.keystore.path": "/tmp/keystore.jks",
     "redis.ssl.keystore.password": "confluent",
     "redis.password": "redis-secret",
     "tasks.max": "1",
     "key.converter":"org.apache.kafka.connect.storage.StringConverter",
     "value.converter":"org.apache.kafka.connect.storage.StringConverter",
     "topics": "users"
}
EOF

sleep 10

log "Verify data is in Redis"
# the connector writes to redis database 1 by default (redis.database)
playground container exec --container redis --command "$REDIS_CLI -n 1 KEYS '*'" > /tmp/result.log  2>&1
cat /tmp/result.log
grep "__kafka.offset.users.0" /tmp/result.log
playground container exec --container redis --command "$REDIS_CLI -n 1 GET key1" > /tmp/result.log  2>&1
cat /tmp/result.log
grep "value1" /tmp/result.log

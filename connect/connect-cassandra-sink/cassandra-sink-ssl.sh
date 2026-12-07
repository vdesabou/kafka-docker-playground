#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.0.10"
then
     logwarn "minimal supported connector version is 2.0.11 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     # the CFK environment skips folder mounts of extra services: the security folder never reaches the cassandra pod
     logwarn "this test is not supported with cfk"
     exit 111
fi

log "Generating a CA, a server certificate for cassandra and a truststore for connect"
mkdir -p ../../connect/connect-cassandra-sink/security
cd ../../connect/connect-cassandra-sink/security
playground tools cert create --output-folder "$PWD" --container connect --container cassandra
chmod 644 kafka.cassandra.keystore.jks kafka.connect.truststore.jks snakeoil-ca-1.crt
cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.ssl.yml"

# cqlsh over TLS (the server certificate is checked against our CA), as the default superuser cassandra
CQLSH_ADMIN="SSL_CERTFILE=/etc/cassandra/secrets/snakeoil-ca-1.crt SSL_VALIDATE=true cqlsh --ssl -u cassandra -p cassandra cassandra"

log "Waiting for Cassandra to be ready (TLS and password authentication)..."
for i in {1..180}; do
  if playground container exec --container cassandra --command "$CQLSH_ADMIN -e 'SELECT now() FROM system.local;'" > /dev/null 2>&1; then
    log "✅ Cassandra is ready!"
    break
  fi
  if [ $i -eq 180 ]; then
    logerror "❌ Cassandra did not become ready after 180 seconds"
    exit 1
  fi
  if [ $((i % 20)) -eq 0 ]; then
    log "⏳ Still waiting for Cassandra... ($i/180 seconds)"
  fi
  sleep 1
done

log "Checking that the native protocol port (9042) presents the certificate signed by our CA"
openssl s_client -connect localhost:9042 -servername cassandra -CAfile ../../connect/connect-cassandra-sink/security/snakeoil-ca-1.crt < /dev/null 2>/dev/null | grep -E "subject=|Verify return code"

log "Creating role connect, allowed to create keyspaces (it gets all the permissions on the keyspace it creates)"
playground container exec --container cassandra --command "$CQLSH_ADMIN -e \"CREATE ROLE IF NOT EXISTS connect WITH PASSWORD = 'connect-secret' AND LOGIN = true; GRANT CREATE ON ALL KEYSPACES TO connect;\""

log "Getting value for cassandra.local.datacenter (2.0.x only), see https://docs.confluent.io/kafka-connect-cassandra/current/index.html#upgrading-to-version-2-0-x"
DATACENTER=$(playground container exec --container cassandra --command "$CQLSH_ADMIN -e 'SELECT data_center FROM system.local;'" | head -5 | tail -1 | tr -d ' ')
log "Data center: $DATACENTER"

log "Sending messages to topic topic1"
playground topic produce -t topic1 --nb-messages 10 --forced-value '{"f1": "value1"}' << 'EOF'
{
  "type": "record",
  "name": "myrecord",
  "fields": [
    {
      "name": "f1",
      "type": "string"
    }
  ]
}
EOF

log "Creating Cassandra Sink connector (TLS with certificate validation, user connect)"
playground connector create-or-update --connector cassandra-sink-ssl  << EOF
{
     "connector.class": "io.confluent.connect.cassandra.CassandraSinkConnector",
     "tasks.max": "1",
     "topics" : "topic1",
     "cassandra.contact.points" : "cassandra",
     "cassandra.keyspace" : "test",
     "cassandra.consistency.level": "ONE",
     "cassandra.local.datacenter":"$DATACENTER",
     "cassandra.security": "PASSWORD",
     "cassandra.username": "connect",
     "cassandra.password": "connect-secret",
     "cassandra.ssl.enabled": "true",
     "cassandra.ssl.truststore.path": "/tmp/truststore.jks",
     "cassandra.ssl.truststore.password": "confluent",
     "confluent.license": "",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1",
     "transforms": "createKey",
     "transforms.createKey.fields": "f1",
     "transforms.createKey.type": "org.apache.kafka.connect.transforms.ValueToKey"
}
EOF

sleep 15

log "Verify messages are in cassandra table test.topic1 (cqlsh over TLS as user connect)"
playground container exec --container cassandra --command "SSL_CERTFILE=/etc/cassandra/secrets/snakeoil-ca-1.crt SSL_VALIDATE=true cqlsh --ssl -u connect -p connect-secret cassandra -e 'select * from test.topic1;'" > /tmp/result.log  2>&1
cat /tmp/result.log
grep "value1" /tmp/result.log

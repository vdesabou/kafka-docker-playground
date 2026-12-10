#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "10.7.99"
then
     logwarn "minimal supported connector version is 10.8.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

cd ../../connect/connect-jdbc-mariadb-sink
if [ ! -f ${PWD}/mariadb-java-client-3.2.0.jar ]
then
     log "Downloading mariadb-java-client-3.2.0.jar"
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/org/mariadb/jdbc/mariadb-java-client/3.2.0/mariadb-java-client-3.2.0.jar
fi
cd -


cd ../../connect/connect-jdbc-mariadb-sink

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/
# the Kerberos variant uses another driver version: two versions on the classpath would make the connector pick one at random
rm -f ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/mariadb-java-client-*.jar
cp ../../connect/connect-jdbc-mariadb-sink/mariadb-java-client-3.2.0.jar ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/mariadb-java-client-3.2.0.jar
cd -
log "Generating a CA, a server certificate for mariadb and a keystore for connect"
mkdir -p ../../connect/connect-jdbc-mariadb-sink/security
cd ../../connect/connect-jdbc-mariadb-sink/security
playground tools cert create --output-folder "$PWD" --container connect --container mariadb
# the mariadb container runs as user mysql and must read the key (test certificate only)
chmod 644 mariadb.key snakeoil-ca-1.crt kafka.connect.keystore.jks
cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.ssl.yml"

log "Requiring a client certificate (REQUIRE SUBJECT ... AND ISSUER ...) for user user"
playground db sql << 'EOF'
ALTER USER 'user'@'%' REQUIRE SUBJECT '/C=US/ST=Ca/L=PaloAlto/O=CONFLUENT/OU=TEST/CN=connect' AND ISSUER '/CN=ca1.test.confluent.io/OU=TEST/O=CONFLUENT/L=PaloAlto/ST=Ca/C=US';
FLUSH PRIVILEGES;
SHOW VARIABLES LIKE 'require_secure_transport';
SELECT user, host, ssl_type, CAST(x509_subject AS CHAR) AS x509_subject FROM mysql.user WHERE user = 'user';
EOF

log "Creating MariaDB sink connector"
playground connector create-or-update --connector mariadb-sink-mtls  << EOF
{
     "connector.class": "io.confluent.connect.jdbc.JdbcSinkConnector",
     "tasks.max": "1",
     "connection.url": "jdbc:mariadb://mariadb:3306/db?user=user&password=password&sslMode=verify-full&serverSslCert=/tmp/ca.pem&keyStore=/tmp/keystore.jks&keyStorePassword=confluent",
     "topics": "orders",
     "auto.create": "true"
}
EOF


log "Sending messages to topic orders"
playground topic produce -t orders --nb-messages 1 << 'EOF'
{
  "type": "record",
  "name": "myrecord",
  "fields": [
    {
      "name": "id",
      "type": "int"
    },
    {
      "name": "product",
      "type": "string"
    },
    {
      "name": "quantity",
      "type": "int"
    },
    {
      "name": "price",
      "type": "float"
    }
  ]
}
EOF

playground topic produce -t orders --nb-messages 1 --forced-value '{"id":2,"product":"foo","quantity":2,"price":0.86583304}' << 'EOF'
{
  "type": "record",
  "name": "myrecord",
  "fields": [
    {
      "name": "id",
      "type": "int"
    },
    {
      "name": "product",
      "type": "string"
    },
    {
      "name": "quantity",
      "type": "int"
    },
    {
      "name": "price",
      "type": "float"
    }
  ]
}
EOF

sleep 5


log "Describing the orders table in DB 'db':"
playground db sql --database db << 'EOF'
describe orders;
EOF

log "Show content of orders table:"
playground db sql --database db << 'EOF'
select * from orders;
EOF

log "Checking that the connections of user user (the connector) are encrypted"
playground db sql << 'EOF' > /tmp/tls-connections.log
SELECT t.processlist_user AS user, t.processlist_host AS host, sbt.variable_value AS tls_version
FROM performance_schema.status_by_thread sbt
JOIN performance_schema.threads t ON t.thread_id = sbt.thread_id
WHERE sbt.variable_name = 'Ssl_version' AND t.processlist_user = 'user';
EOF
cat /tmp/tls-connections.log
if ! grep -q "TLSv1" /tmp/tls-connections.log
then
     logerror "❌ no TLS connection found for user user"
     exit 1
fi
log "✅ the connections of user user use TLS"

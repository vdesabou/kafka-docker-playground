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

REALM="EXAMPLE.COM"

# 3.5.11 and not the 3.2.0 of the other scripts of this folder: with 3.2.0 the Kerberos login fails with
# "GSSException: Defective token detected (Mechanism level: GSSHeader did not find the right tag)", the
# GSSAPI exchange of the driver was reworked since
cd ../../connect/connect-jdbc-mariadb-sink
if [ ! -f ${PWD}/mariadb-java-client-3.5.11.jar ]
then
     log "Downloading mariadb-java-client-3.5.11.jar"
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/org/mariadb/jdbc/mariadb-java-client/3.5.11/mariadb-java-client-3.5.11.jar
fi
cd -

cd ../../connect/connect-jdbc-mariadb-sink

# Copy JAR files to confluent-hub, after removing any other MariaDB driver: two versions on the classpath
# would make the connector pick one at random
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/
rm -f ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/mariadb-java-client-*.jar
cp ../../connect/connect-jdbc-mariadb-sink/mariadb-java-client-3.5.11.jar ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/mariadb-java-client-3.5.11.jar
cd -
PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
# same KDC, MariaDB and JAAS setup as connect/connect-jdbc-mariadb-source/mariadb-jdbc-source-kerberos.sh
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.kerberos.yml"

log "⏳ Waiting for the KDC to create the realm and export the keytabs"
playground container logs --container kdc-server --wait-for-log "✅ KDC ready for realm ${REALM}" --max-wait 300

log "⏳ Waiting for MariaDB with the auth_gssapi plugin"
playground container logs --container mariadb --wait-for-log "ready for connections" --max-wait 300

log "Creating the connectuser account (IDENTIFIED VIA gssapi: it has no password and can only log in with Kerberos)"
# ALL on db.* because the sink creates the orders table itself with auto.create
playground db sql --database db << EOF
CREATE USER 'connectuser'@'%' IDENTIFIED VIA gssapi USING 'connectuser@${REALM}';
GRANT ALL PRIVILEGES ON db.* TO 'connectuser'@'%';
EOF

log "Creating MariaDB sink connector with Kerberos authentication"
# no password in the URL: Connector/J logs in with the JAAS entry Krb5ConnectorContext (keytab of
# connectuser), see connect/connect-jdbc-mariadb-source/kerberos/connect-jaas.conf
playground connector create-or-update --connector mariadb-sink-kerberos << EOF
{
     "connector.class": "io.confluent.connect.jdbc.JdbcSinkConnector",
     "tasks.max": "1",
     "connection.url": "jdbc:mariadb://mariadb.kerberos-demo.local:3306/db?user=connectuser&useSSL=false",
     "topics": "orders",
     "auto.create": "true"
}
EOF

log "Sending messages to topic orders"
playground topic produce -t orders --nb-messages 3 << 'EOF'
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

playground db wait-for-rows --table orders --min-expected-rows 3 --database db --max-wait 240

log "Show content of orders table:"
playground db sql --database db << 'EOF'
select * from orders;
EOF

log "🧪 The account is defined with the gssapi plugin only: it has no password, so any session of connectuser is Kerberos"
playground db sql --database db > /tmp/result.log 2>&1 << 'EOF'
SHOW CREATE USER 'connectuser'@'%';
EOF
cat /tmp/result.log
grep -i "IDENTIFIED VIA gssapi" /tmp/result.log

log "🧪 The connector has a session open as connectuser"
playground db sql --database db > /tmp/result.log 2>&1 << 'EOF'
SELECT user, host, db FROM information_schema.processlist WHERE user = 'connectuser';
EOF
cat /tmp/result.log
grep "connectuser" /tmp/result.log

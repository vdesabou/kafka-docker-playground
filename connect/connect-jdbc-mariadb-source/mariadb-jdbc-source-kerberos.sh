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
cd ../../connect/connect-jdbc-mariadb-source
if [ ! -f ${PWD}/mariadb-java-client-3.5.11.jar ]
then
     log "Downloading mariadb-java-client-3.5.11.jar"
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/org/mariadb/jdbc/mariadb-java-client/3.5.11/mariadb-java-client-3.5.11.jar
fi
cd -

cd ../../connect/connect-jdbc-mariadb-source

# Copy JAR files to confluent-hub, after removing any other MariaDB driver: two versions on the classpath
# would make the connector pick one at random
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/
rm -f ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/mariadb-java-client-*.jar
cp ../../connect/connect-jdbc-mariadb-source/mariadb-java-client-3.5.11.jar ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/mariadb-java-client-3.5.11.jar
cd -
PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.kerberos.yml"

log "⏳ Waiting for the KDC to create the realm and export the keytabs"
playground container logs --container kdc-server --wait-for-log "✅ KDC ready for realm ${REALM}" --max-wait 300

log "🔑 The database service keytab holds the mariadb/<host> principal"
playground container exec --container kdc-server --command "klist -ke /shared/mariadb.keytab"

log "⏳ Waiting for MariaDB with the auth_gssapi plugin"
playground container logs --container mariadb --wait-for-log "ready for connections" --max-wait 300
playground db sql --database db << 'EOF'
SELECT plugin_name, plugin_status, plugin_library FROM information_schema.plugins WHERE plugin_name = 'gssapi';
EOF

log "Creating the connectuser account (IDENTIFIED VIA gssapi: it has no password and can only log in with Kerberos), and the CUSTOMERS table"
# the principal connectuser@EXAMPLE.COM is mapped to the MariaDB user connectuser, USING also checks the realm
playground db sql --database db << EOF
CREATE USER 'connectuser'@'%' IDENTIFIED VIA gssapi USING 'connectuser@${REALM}';
GRANT SELECT ON db.* TO 'connectuser'@'%';

USE db;

CREATE TABLE CUSTOMERS (
  id          INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  first_name  VARCHAR(50),
  last_name   VARCHAR(50),
  email       VARCHAR(50),
  create_ts   TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  update_ts   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
);

INSERT INTO CUSTOMERS (first_name, last_name, email) VALUES ('Rica', 'Blaisdell', 'rblaisdell0@rambler.ru');
INSERT INTO CUSTOMERS (first_name, last_name, email) VALUES ('Ruthie', 'Brockherst', 'rbrockherst1@ow.ly');
EOF

log "Creating MariaDB source connector with Kerberos authentication"
# no password in the URL: Connector/J logs in with the JAAS entry Krb5ConnectorContext (keytab of
# connectuser), and the server asks for GSSAPI because that is how the account is defined
playground connector create-or-update --connector mariadb-source-kerberos << EOF
{
     "connector.class": "io.confluent.connect.jdbc.JdbcSourceConnector",
     "tasks.max": "1",
     "connection.url": "jdbc:mariadb://mariadb.kerberos-demo.local:3306/db?user=connectuser&useSSL=false",
     "table.whitelist": "CUSTOMERS",
     "mode": "timestamp+incrementing",
     "timestamp.column.name": "update_ts",
     "incrementing.column.name": "id",
     "topic.prefix": "mariadb-"
}
EOF

log "Verifying topic mariadb-CUSTOMERS"
playground topic consume --topic mariadb-CUSTOMERS --min-expected-messages 2 --timeout 120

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

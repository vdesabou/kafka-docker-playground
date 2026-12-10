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

cd ../../connect/connect-jdbc-mariadb-source
if [ ! -f ${PWD}/mariadb-java-client-3.2.0.jar ]
then
     log "Downloading mariadb-java-client-3.2.0.jar"
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/org/mariadb/jdbc/mariadb-java-client/3.2.0/mariadb-java-client-3.2.0.jar
fi
cd -


cd ../../connect/connect-jdbc-mariadb-source

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/
# the Kerberos variant uses another driver version: two versions on the classpath would make the connector pick one at random
rm -f ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/mariadb-java-client-*.jar
cp ../../connect/connect-jdbc-mariadb-source/mariadb-java-client-3.2.0.jar ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/mariadb-java-client-3.2.0.jar
cd -
log "Generating a CA, a server certificate for mariadb and a keystore for connect"
mkdir -p ../../connect/connect-jdbc-mariadb-source/security
cd ../../connect/connect-jdbc-mariadb-source/security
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

log "Create table"
playground db sql --database db << EOF
USE db;

CREATE TABLE CUSTOMERS (
  id          INT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  first_name  VARCHAR(50),
  last_name   VARCHAR(50),
  email       VARCHAR(50),
  gender      VARCHAR(50),
  club_status VARCHAR(20),
  comments    VARCHAR(90),
  create_ts   TIMESTAMP DEFAULT CURRENT_TIMESTAMP,
  update_ts   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
);


INSERT INTO CUSTOMERS (first_name, last_name, email, gender, club_status, comments) VALUES ('Rica', 'Blaisdell', 'rblaisdell0@rambler.ru', 'Female', 'bronze', 'Universal optimal hierarchy');

describe CUSTOMERS;
select * from CUSTOMERS;
EOF

log "Adding an element to the table"
playground db sql --database db << EOF
USE db;

INSERT INTO CUSTOMERS (first_name, last_name, email, gender, club_status, comments) VALUES ('Ruthie', 'Brockherst', 'rbrockherst1@ow.ly', 'Female', 'platinum', 'Reverse-engineered tangible interface');
EOF

log "Show content of CUSTOMERS table:"
playground db sql --database db << 'EOF'
select * from CUSTOMERS;
EOF

log "Creating MariaDB source connector"
playground connector create-or-update --connector mariadb-source-mtls  << EOF
{
     "connector.class": "io.confluent.connect.jdbc.JdbcSourceConnector",
     "tasks.max": "1",
     "connection.url": "jdbc:mariadb://mariadb:3306/db?user=user&password=password&sslMode=verify-full&serverSslCert=/tmp/ca.pem&keyStore=/tmp/keystore.jks&keyStorePassword=confluent",
     "table.whitelist": "CUSTOMERS",
     "mode": "timestamp+incrementing",
     "timestamp.column.name": "update_ts",
     "incrementing.column.name": "id",
     "topic.prefix": "mariadb-"
}
EOF

sleep 10

log "Verifying topic mariadb-CUSTOMERS"
playground topic consume --topic mariadb-CUSTOMERS --min-expected-messages 2 --timeout 60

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

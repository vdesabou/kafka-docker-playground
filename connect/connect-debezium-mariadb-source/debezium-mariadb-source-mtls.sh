#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "5.9.99" && version_gt $CONNECTOR_TAG "1.9.9"
then
    logwarn "connector version >= 2.0.0 do not support CP versions < 6.0.0"
    exit 111
fi

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.9.99"
then
     logwarn "minimal supported connector version is 3.0.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

if [ -z "$CONNECTOR_TAG" ]
then
    # 3.0.x fails on CP 8.4.1 with java.lang.NoClassDefFoundError: org/apache/kafka/common/utils/Sanitizer
    CONNECTOR_TAG=3.7.1
fi

if [ ! -f debezium-connector-mariadb-${CONNECTOR_TAG}.tar.gz ]
then
    curl -L -o debezium-connector-mariadb-${CONNECTOR_TAG}.tar.gz https://repo1.maven.org/maven2/io/debezium/debezium-connector-mariadb/${CONNECTOR_TAG}.Final/debezium-connector-mariadb-${CONNECTOR_TAG}.Final-plugin.tar.gz
fi
# extract the requested version only: the jars of another version left in the folder would be loaded too
rm -rf debezium-connector-mariadb
tar xfz debezium-connector-mariadb-${CONNECTOR_TAG}.tar.gz


VERSION=$CONNECTOR_TAG
unset CONNECTOR_TAG

cd ../../connect/connect-debezium-mariadb-source

# Copy debezium-connector-mariadb directory to confluent-hub
if [ -d debezium-connector-mariadb ]; then
    rm -rf ../../confluent-hub/debezium-connector-mariadb
    mkdir -p ../../confluent-hub/debezium-connector-mariadb/jars/
    cp -r debezium-connector-mariadb/* ../../confluent-hub/debezium-connector-mariadb/jars/
fi

cd -

log "Generating a CA, a server certificate for mariadb and a keystore/truststore for connect"
mkdir -p ../../connect/connect-debezium-mariadb-source/security
cd ../../connect/connect-debezium-mariadb-source/security
playground tools cert create --output-folder "$PWD" --container connect --container mariadb
# the mariadb container runs as user mysql and must read the key (test certificate only)
chmod 644 mariadb.key
cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.ssl.yml"

log "Requiring a client certificate for user debezium (REQUIRE SUBJECT ... AND ISSUER ...)"
playground db sql << 'EOF'
ALTER USER 'debezium'@'%' REQUIRE SUBJECT '/C=US/ST=Ca/L=PaloAlto/O=CONFLUENT/OU=TEST/CN=connect' AND ISSUER '/CN=ca1.test.confluent.io/OU=TEST/O=CONFLUENT/L=PaloAlto/ST=Ca/C=US';
FLUSH PRIVILEGES;
SHOW VARIABLES LIKE 'require_secure_transport';
SELECT user, host, ssl_type, CAST(x509_subject AS CHAR) AS x509_subject FROM mysql.user WHERE user = 'debezium';
EOF

log "Create table"
playground db sql --database db << EOF
USE mydb;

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
USE mydb;

INSERT INTO CUSTOMERS (first_name, last_name, email, gender, club_status, comments) VALUES ('Ruthie', 'Brockherst', 'rbrockherst1@ow.ly', 'Female', 'platinum', 'Reverse-engineered tangible interface');
EOF

log "Creating Debezium MySQL source connector"
playground connector create-or-update --connector debezium-mariadb-source-mtls  << EOF
{
  "connector.class": "io.debezium.connector.mariadb.MariaDbConnector",
  "tasks.max": "1",
  "database.hostname": "mariadb",
  "database.port": "3306",
  "database.user": "debezium",
  "database.password": "dbz",
  "database.server.id": "223344",

  "database.ssl.mode": "verify-full",
  "database.ssl.truststore": "/tmp/truststore.jks",
  "database.ssl.truststore.password": "confluent",
  "database.ssl.keystore": "/tmp/keystore.jks",
  "database.ssl.keystore.password": "confluent",

  "database.names" : "mydb",
  "_comment": "old version before 2.x",
  "database.server.name": "server1",
  "database.history.kafka.bootstrap.servers": "broker:9092",
  "database.history.kafka.topic": "schema-changes.mydb",
  "_comment": "new version since 2.x",
  "topic.prefix": "server1",
  "schema.history.internal.kafka.bootstrap.servers": "broker:9092",
  "schema.history.internal.kafka.topic": "schema-changes.mydb",

  "transforms": "RemoveDots",
  "transforms.RemoveDots.type": "org.apache.kafka.connect.transforms.RegexRouter",
  "transforms.RemoveDots.regex": "(.*)\\\\.(.*)\\\\.(.*)",
  "transforms.RemoveDots.replacement": "\$1_\$2_\$3",

  "_comment:": "remove _ to use ExtractNewRecordState smt",
  "_transforms": "unwrap,RemoveDots",
  "_transforms.unwrap.type": "io.debezium.transforms.ExtractNewRecordState"
}
EOF

sleep 5

log "Verifying topic server1_mydb_CUSTOMERS"
playground topic consume --topic server1_mydb_CUSTOMERS --min-expected-messages 2 --timeout 60

log "Checking that the connections of user debezium are encrypted"
playground db sql << 'EOF' > /tmp/tls-connections.log
SELECT t.processlist_user AS user, t.processlist_host AS host, sbt.variable_value AS tls_version
FROM performance_schema.status_by_thread sbt
JOIN performance_schema.threads t ON t.thread_id = sbt.thread_id
WHERE sbt.variable_name = 'Ssl_version' AND t.processlist_user = 'debezium';
EOF
cat /tmp/tls-connections.log
if ! grep -q "TLSv1" /tmp/tls-connections.log
then
     logerror "❌ no TLS connection found for user debezium"
     exit 1
fi
log "✅ the connections of user debezium use TLS"

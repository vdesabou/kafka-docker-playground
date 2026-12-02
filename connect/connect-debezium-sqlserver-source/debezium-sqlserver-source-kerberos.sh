#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "5.9.99" && version_gt $CONNECTOR_TAG "1.9.9"
then
    logwarn "connector version >= 2.0.0 do not support CP versions < 6.0.0"
    exit 111
fi

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.4.99"
then
     logwarn "minimal supported connector version is 2.5.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

REALM="KDEMO.LOCAL"
NETBIOS="KDEMO"

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
# The Kerberos realm is a Samba Active Directory domain: SQL Server resolves the domain and its controller with the
# DNS of samba-ad-dc (dns: of the compose override), which Kubernetes pods do not get
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     logwarn "this test is not supported with cfk: SQL Server must use the Samba AD domain controller as its DNS server"
     exit 111
fi
# same Samba Active Directory and SSSD setup as connect/connect-jdbc-sqlserver-source/sqlserver-microsoft-kerberos.sh
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.kerberos.yml"

# The Microsoft JDBC driver authenticates with Kerberos through Subject.getSubject(), which JDK 24 made
# permanently unsupported (JEP 486). The connector then fails with "getSubject is not supported",
# whatever the Kerberos setup, and the Connect image of CP 8.3 and later ships Java 25: install a
# JDK 21 on the worker instead of skipping the example.
JAVA_MAJOR=$(playground container exec --container connect --command "java -version" 2>&1 | grep -oE 'version "[0-9]+' | grep -oE '[0-9]+' | head -1)
if [ -n "$JAVA_MAJOR" ] && [ "$JAVA_MAJOR" -ge 23 ]
then
     log "🤎 the Connect worker runs Java $JAVA_MAJOR: the Microsoft JDBC driver cannot do Kerberos from Java 23 on (Subject.getSubject throws UnsupportedOperationException), switching it to JDK 21"
     playground container change-jdk --container connect --version 21
fi

log "⏳ Waiting for the Active Directory domain to be provisioned"
playground container logs --container samba-ad-dc --wait-for-log "✅ domain ${REALM} ready" --max-wait 600

log "⏳ Waiting for SQL Server to be ready with Kerberos enabled"
playground container logs --container sqlserver --wait-for-log "SQL Server is now ready for client connections" --max-wait 600

log "Creating the database with CDC enabled, and the Windows login of the Kafka Connect principal"
# db_owner: Debezium reads the cdc schema and the change tables, and needs to query the CDC metadata
playground db sql << EOF
CREATE DATABASE testDB;
GO
USE testDB;
EXEC sys.sp_cdc_enable_db;

CREATE TABLE customers (
  id INTEGER IDENTITY(1001,1) NOT NULL PRIMARY KEY,
  first_name VARCHAR(255) NOT NULL,
  last_name VARCHAR(255) NOT NULL,
  email VARCHAR(255) NOT NULL
);
INSERT INTO customers(first_name,last_name,email)
  VALUES ('Sally','Thomas','sally.thomas@acme.com');
INSERT INTO customers(first_name,last_name,email)
  VALUES ('George','Bailey','gbailey@foobar.com');
INSERT INTO customers(first_name,last_name,email)
  VALUES ('Edward','Walker','ed@walker.com');
INSERT INTO customers(first_name,last_name,email)
  VALUES ('Anne','Kretchmar','annek@noanswer.org');
EXEC sys.sp_cdc_enable_table @source_schema = 'dbo', @source_name = 'customers', @role_name = NULL, @supports_net_changes = 0;
GO
CREATE LOGIN [${NETBIOS}\connectuser] FROM WINDOWS;
GO
USE testDB;
CREATE USER [${NETBIOS}\connectuser] FOR LOGIN [${NETBIOS}\connectuser];
ALTER ROLE db_owner ADD MEMBER [${NETBIOS}\connectuser];
GO
EOF

log "Creating Debezium SQL Server source connector with Kerberos authentication"
# no database.password: the database.* keys that are not Debezium options (integratedSecurity,
# authenticationScheme, encrypt) are passed to the Microsoft JDBC driver, which authenticates with the
# SQLJDBCDriver JAAS entry, see connect/connect-jdbc-sqlserver-source/kerberos/connect-jaas.conf
playground connector create-or-update --connector debezium-sqlserver-source-kerberos << EOF
{
  "connector.class": "io.debezium.connector.sqlserver.SqlServerConnector",
  "tasks.max": "1",
  "database.hostname": "sqlserver.kdemo.local",
  "database.port": "1433",
  "database.user": "${NETBIOS}\\\\connectuser",
  "database.names": "testDB",
  "database.encrypt": "false",
  "database.integratedSecurity": "true",
  "database.authenticationScheme": "JavaKerberos",
  "topic.prefix": "server1",
  "schema.history.internal.kafka.bootstrap.servers": "broker:9092",
  "schema.history.internal.kafka.topic": "schema-changes.inventory",
  "key.converter": "io.confluent.connect.avro.AvroConverter",
  "key.converter.schema.registry.url": "http://schema-registry:8081",
  "value.converter": "io.confluent.connect.avro.AvroConverter",
  "value.converter.schema.registry.url": "http://schema-registry:8081"
}
EOF

log "Verifying the 4 snapshot records in topic server1.testDB.dbo.customers"
# the first Kerberos connection of the driver (service ticket from the KDC, then the TDS handshake)
# takes about a minute and a half on a cold container
playground topic consume --topic server1.testDB.dbo.customers --min-expected-messages 4 --timeout 240

log "Inserting a row: it is captured by CDC, through the same Kerberos connection"
playground db sql << 'EOF'
USE testDB;
INSERT INTO customers(first_name,last_name,email) VALUES ('Pam','Thomas','pam@office.com');
GO
EOF

log "Verifying the streamed record in topic server1.testDB.dbo.customers"
playground topic consume --topic server1.testDB.dbo.customers --min-expected-messages 5 --timeout 240 > /tmp/result.log 2>&1
cat /tmp/result.log
grep "Pam" /tmp/result.log

log "🧪 SQL Server confirms the session of the connector was authenticated with Kerberos"
playground db sql > /tmp/result.log 2>&1 << 'EOF'
SELECT c.auth_scheme, s.login_name
FROM sys.dm_exec_connections c
JOIN sys.dm_exec_sessions s ON s.session_id = c.session_id
WHERE s.login_name = 'KDEMO\connectuser';
GO
EOF
cat /tmp/result.log
grep "KERBEROS" /tmp/result.log

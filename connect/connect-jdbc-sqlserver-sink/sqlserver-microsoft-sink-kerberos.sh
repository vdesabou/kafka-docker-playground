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
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.microsoft-kerberos.yml"

# The Microsoft JDBC driver authenticates with Kerberos through Subject.getSubject(), which JDK 24 made
# permanently unsupported (JEP 486). The connector then fails with "Could not connect to database.
# getSubject is not supported", whatever the Kerberos setup, and the Connect image of CP 8.3 and later
# ships Java 25: install a JDK 21 on the worker instead of skipping the example.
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

log "Creating the database and the Windows login of the Kafka Connect principal"
# db_owner because the sink creates the table itself with auto.create
playground db sql << EOF
CREATE DATABASE testDB;
GO
CREATE LOGIN [${NETBIOS}\connectuser] FROM WINDOWS;
GO
USE testDB;
CREATE USER [${NETBIOS}\connectuser] FOR LOGIN [${NETBIOS}\connectuser];
ALTER ROLE db_owner ADD MEMBER [${NETBIOS}\connectuser];
GO
EOF

log "Creating JDBC SQL Server (with Microsoft driver) sink connector with Kerberos authentication"
# no connection.user and no connection.password: the driver authenticates with the SQLJDBCDriver JAAS
# entry, see connect/connect-jdbc-sqlserver-source/kerberos/connect-jaas.conf
playground connector create-or-update --connector sqlserver-sink-kerberos << EOF
{
    "connector.class": "io.confluent.connect.jdbc.JdbcSinkConnector",
    "tasks.max": "1",
    "connection.url": "jdbc:sqlserver://sqlserver.kdemo.local:1433;databaseName=testDB;encrypt=false;authenticationScheme=JavaKerberos;integratedSecurity=true;",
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

# the first Kerberos connection of the driver (service ticket from the KDC, then the TDS handshake)
# takes about a minute and a half on a cold container
# --database testDB: without it the count runs against master, the default database of the container,
# and the table is never found even though the sink created it
playground db wait-for-rows --table orders --min-expected-rows 3 --max-wait 240 --database testDB

log "Show content of orders table:"
playground db sql << 'EOF'
USE testDB;
SELECT * FROM orders;
GO
EOF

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

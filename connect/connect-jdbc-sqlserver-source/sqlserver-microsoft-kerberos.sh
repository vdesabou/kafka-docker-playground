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

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
# The Kerberos realm is a Samba Active Directory domain: SQL Server resolves the domain and its controller with the
# DNS of samba-ad-dc (dns: of the compose override), which Kubernetes pods do not get
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     logwarn "this test is not supported with cfk: SQL Server must use the Samba AD domain controller as its DNS server"
     exit 111
fi
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.microsoft-kerberos.yml"

# The Microsoft JDBC driver authenticates with Kerberos through Subject.getSubject(), which JDK 24 made
# permanently unsupported (JEP 486, the security manager is gone and -Djava.security.manager=allow no
# longer helps). The connector then fails with "Could not connect to database. getSubject is not
# supported", whatever the Kerberos setup. Rather than skip the example on a recent CP (the Connect
# image of CP 8.3 and later ships Java 25), install a JDK 21 on the worker and carry on.
# Checked on the worker rather than guessed from the CP version.
JAVA_MAJOR=$(playground container exec --container connect --command "java -version" 2>&1 | grep -oE 'version "[0-9]+' | grep -oE '[0-9]+' | head -1)
if [ -n "$JAVA_MAJOR" ] && [ "$JAVA_MAJOR" -ge 23 ]
then
     log "🤎 the Connect worker runs Java $JAVA_MAJOR: the Microsoft JDBC driver cannot do Kerberos from Java 23 on (Subject.getSubject throws UnsupportedOperationException), switching it to JDK 21"
     playground container change-jdk --container connect --version 21
fi

log "⏳ Waiting for the Active Directory domain to be provisioned"
playground container logs --container samba-ad-dc --wait-for-log "✅ domain KDEMO.LOCAL ready" --max-wait 600

log "⏳ Waiting for SQL Server to be ready with Kerberos enabled"
playground container logs --container sqlserver --wait-for-log "SQL Server is now ready for client connections" --max-wait 600

log "🔑 The keytab SQL Server uses holds the MSSQLSvc SPNs (klist lives in the domain controller image)"
playground container exec --container samba-ad-dc --command "klist -k /shared/mssql.keytab"

log "Create table, and the Windows login for the Kafka Connect principal"
playground db sql << EOF
CREATE DATABASE testDB;
GO
USE testDB;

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
GO

-- 🔑 the connector authenticates as this Active Directory account, there is no SQL login or password
CREATE LOGIN [KDEMO\connectuser] FROM WINDOWS;
GO
USE testDB;
CREATE USER [KDEMO\connectuser] FOR LOGIN [KDEMO\connectuser];
ALTER ROLE db_datareader ADD MEMBER [KDEMO\connectuser];
GO
EOF

log "Creating JDBC SQL Server (with Microsoft driver) source connector with Kerberos authentication"
playground connector create-or-update --connector sqlserver-source  << EOF
{
     "connector.class": "io.confluent.connect.jdbc.JdbcSourceConnector",
     "tasks.max": "1",
     "connection.url": "jdbc:sqlserver://sqlserver.kdemo.local:1433;databaseName=testDB;encrypt=false;authenticationScheme=JavaKerberos;integratedSecurity=true;",
     "table.whitelist": "customers",
     "mode": "incrementing",
     "incrementing.column.name": "id",
     "topic.prefix": "sqlserver-",
     "validate.non.null":"false",
     "errors.log.enable": "true",
     "errors.log.include.messages": "true"
}
EOF

log "Inserting a row once the connector is running"
playground db sql << EOF
USE testDB;
INSERT INTO customers(first_name,last_name,email) VALUES ('Pam','Thomas','pam@office.com');
GO
EOF

# the first Kerberos connection of the driver (service ticket from the KDC, then the TDS handshake)
# takes about a minute and a half on a cold container, well over the 60 seconds used elsewhere
log "Verifying topic sqlserver-customers"
playground topic consume --topic sqlserver-customers --min-expected-messages 5 --timeout 240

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

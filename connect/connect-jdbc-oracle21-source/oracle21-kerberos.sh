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
# the Kerberos principal is the database user, so it cannot be a C## common user: the externally
# identified user lives in the ORCLPDB1 pluggable database and the connector uses its service
PDB="ORCLPDB1"
DB_USER="CONNECTUSER@${REALM}"

create_or_get_oracle_image "LINUX.X64_213000_db_home.zip" "../../connect/connect-jdbc-oracle21-source/ora-setup-scripts"

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
# The database accepts only tickets for oracle/<its own hostname>: oracle.kerberos-demo.local with docker, while a
# Kubernetes pod hostname cannot have dots (the pod is just oracle, and the clients ask for oracle/oracle.kerberos-demo.local)
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     logwarn "this test is not supported with cfk: the Oracle database accepts only Kerberos tickets for oracle/<its hostname>, and a pod hostname cannot be oracle.kerberos-demo.local"
     exit 111
fi
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.kerberos.yml"

# The Oracle thin driver authenticates with Kerberos through Subject.getSubject(), which JDK 24 made
# permanently unsupported (JEP 486, the security manager is gone and -Djava.security.manager=allow no
# longer helps). The connector then fails with "Could not connect to database. getSubject is not
# supported", whatever the Kerberos setup. Checked on the worker rather than guessed from the CP version.
JAVA_MAJOR=$(playground container exec --container connect --command "java -version" 2>&1 | grep -oE 'version "[0-9]+' | grep -oE '[0-9]+' | head -1)
if [ -n "$JAVA_MAJOR" ] && [ "$JAVA_MAJOR" -ge 23 ]
then
     log "🤎 the Connect worker runs Java $JAVA_MAJOR: the Oracle thin driver cannot do Kerberos from Java 23 on (Subject.getSubject throws UnsupportedOperationException), switching it to JDK 21"
     playground container change-jdk --container connect --version 21
fi

log "⏳ Waiting for the KDC to create the realm and export the keytabs"
playground container logs --container kdc-server --wait-for-log "✅ KDC ready for realm ${REALM}" --max-wait 300

log "⏳ Waiting for the Oracle database"
playground container logs --container oracle --wait-for-log "DATABASE IS READY TO USE" --max-wait 900

log "🔑 The database service keytab holds the oracle/<host> principal"
playground container exec --container kdc-server --command "klist -ke /shared/oracle.keytab"

log "🔑 Creating the ticket cache the connector will use (this is what connection.oracle.net.kerberos5_cc_name points at)"
playground container exec --container kdc-server --command "\
  kinit -k -t /shared/connectuser.keytab -c /shared/connectuser.ccache connectuser@${REALM} && \
  chmod 644 /shared/connectuser.ccache && klist -c /shared/connectuser.ccache"

# Oracle 21c has a read-only Oracle home: the database and okinit read the network config from
# $ORACLE_BASE_HOME/network/admin (/opt/oracle/homes/OraDB21Home1), whose sqlnet.ora is a symlink to the dbconfig
# copy below, not from $ORACLE_HOME/network/admin as on 19c (where both paths are the same file)
log "🔧 Enabling Kerberos on the database side (sqlnet.ora)"
playground container exec --container oracle --command "cat >> /opt/oracle/oradata/dbconfig/ORCLCDB/sqlnet.ora << 'EOF'

SQLNET.AUTHENTICATION_SERVICES=(BEQ,KERBEROS5)
SQLNET.KERBEROS5_CONF=/shared/krb5.conf
SQLNET.KERBEROS5_CONF_MIT=TRUE
SQLNET.KERBEROS5_KEYTAB=/shared/oracle.keytab
SQLNET.AUTHENTICATION_KERBEROS5_SERVICE=oracle
SQLNET.FALLBACK_AUTHENTICATION=TRUE
EOF"
playground container exec --container oracle --command "cat /opt/oracle/oradata/dbconfig/ORCLCDB/sqlnet.ora"

log "Creating the externally identified user in ${PDB}"
playground db sql << EOF
ALTER SESSION SET CONTAINER=${PDB};
CREATE USER "${DB_USER}" IDENTIFIED EXTERNALLY;
GRANT CREATE SESSION, CREATE TABLE, CREATE SEQUENCE TO "${DB_USER}";
ALTER USER "${DB_USER}" QUOTA 100M ON users;
exit;
EOF

###############################################################################
log "🧪 Checking that a Kerberos principal can log in with no password at all"
###############################################################################
playground container exec --container oracle --command "\
  export KRB5CCNAME=/tmp/krb5cc_okinit && \
  \$ORACLE_HOME/bin/okinit -k -t /shared/connectuser.keytab connectuser@${REALM} && \
  echo 'select user as logged_in_as from dual;' | \$ORACLE_HOME/bin/sqlplus -s /@//oracle.kerberos-demo.local:1521/${PDB}"

log "Inserting initial data in the schema of the Kerberos user"
playground db sql << EOF
ALTER SESSION SET CONTAINER=${PDB};
CREATE TABLE "${DB_USER}".CUSTOMERS (
  id NUMBER(10) GENERATED BY DEFAULT ON NULL AS IDENTITY (START WITH 42) NOT NULL PRIMARY KEY,
  first_name VARCHAR(50),
  last_name VARCHAR(50),
  email VARCHAR(50)
);
INSERT INTO "${DB_USER}".CUSTOMERS (first_name, last_name, email) VALUES ('Bob', 'Smith', 'bob@acme.com');
INSERT INTO "${DB_USER}".CUSTOMERS (first_name, last_name, email) VALUES ('Alice', 'Jones', 'alice@acme.com');
INSERT INTO "${DB_USER}".CUSTOMERS (first_name, last_name, email) VALUES ('Carol', 'Brown', 'carol@acme.com');
COMMIT;
exit;
EOF

log "Creating JDBC Oracle source connector with Kerberos authentication"
# no connection.user and no connection.password: the connector authenticates with the ticket cache
playground connector create-or-update --connector oracle-source-kerberos << EOF
{
     "connector.class": "io.confluent.connect.jdbc.JdbcSourceConnector",
     "tasks.max": "1",
     "connection.url": "jdbc:oracle:thin:@oracle.kerberos-demo.local:1521/${PDB}",
     "connection.oracle.net.authentication_services": "(KERBEROS5)",
     "connection.oracle.net.kerberos5_cc_name": "/shared/connectuser.ccache",
     "connection.oracle.net.kerberos5_mutual_authentication": "true",
     "numeric.mapping": "best_fit",
     "mode": "incrementing",
     "incrementing.column.name": "ID",
     "table.whitelist": "CUSTOMERS",
     "topic.prefix": "oracle-",
     "validate.non.null": "false",
     "errors.log.enable": "true",
     "errors.log.include.messages": "true"
}
EOF

log "Verifying topic oracle-CUSTOMERS"
playground topic consume --topic oracle-CUSTOMERS --min-expected-messages 3 --timeout 60

#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.14.8"
then
     logwarn "minimal supported connector version is 2.14.9 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

# The connector always gives oracle.password (default "") to its UCP pool, and UCP with an empty password fails the
# Kerberos login: ORA-12631, Username retrieval failed. Checked with 2.15.3, the latest release; no fix planned yet, so
# every released version is skipped. A --connector-zip build (no CONNECTOR_TAG) still runs, to test a fix. When a
# release fixes it, skip only the versions before it: ! version_gt "$CONNECTOR_TAG" "<last broken version>"
if [ -n "$CONNECTOR_TAG" ]
then
     logwarn "Kerberos authentication fails with Oracle CDC Source $CONNECTOR_TAG (connector bug, no fixed version yet): ORA-12631, Username retrieval failed, see https://github.com/vdesabou/kafka-docker-playground/issues/10759"
     exit 111
fi

REALM="EXAMPLE.COM"
# LogMiner runs in the root container, so the connector needs a C## common user. With Kerberos the
# authenticated principal *is* the database user name, so the principal is called c##connectuser and
# Oracle matches it against the quoted upper case user below.
DB_USER="C##CONNECTUSER@${REALM}"
CCACHE="/shared/c##connectuser.ccache"

if [ ! -z "$GITHUB_RUN_NUMBER" ]
then
     # running with github actions
     remove_cdb_oracle_image "LINUX.X64_213000_db_home.zip" "../../connect/connect-cdc-oracle21-source/ora-setup-scripts-cdb-table"
fi

create_or_get_oracle_image "LINUX.X64_213000_db_home.zip" "../../connect/connect-cdc-oracle21-source/ora-setup-scripts-pdb-table"

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
# The database accepts only tickets for oracle/<its own hostname>: oracle.kerberos-demo.local with docker, while a
# Kubernetes pod hostname cannot have dots (the pod is just oracle, and the clients ask for oracle/oracle.kerberos-demo.local)
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     logwarn "this test is not supported with cfk: the Oracle database accepts only Kerberos tickets for oracle/<its hostname>, and a pod hostname cannot be oracle.kerberos-demo.local"
     exit 111
fi
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.pdb-table-kerberos.yml"

# The Oracle thin driver authenticates with Kerberos through Subject.getSubject(), which throws
# UnsupportedOperationException from Java 23 on. Java 24 then removed the ability to enable the security
# manager (JEP 486), so even -Djava.security.manager=allow stops helping. The connector fails with
# "getSubject is not supported" whatever the Kerberos setup.
JAVA_MAJOR=$(playground container exec --container connect --command "java -version" 2>&1 | grep -oE 'version "[0-9]+' | grep -oE '[0-9]+' | head -1)
if [ -n "$JAVA_MAJOR" ] && [ "$JAVA_MAJOR" -ge 23 ]
then
     log "🤎 the Connect worker runs Java $JAVA_MAJOR: the Oracle thin driver cannot do Kerberos from Java 23 on (Subject.getSubject throws UnsupportedOperationException), switching it to JDK 21"
     playground container change-jdk --container connect --version 21
fi

log "⏳ Waiting for the KDC to create the realm and export the keytabs"
playground container logs --container kdc-server --wait-for-log "✅ KDC ready for realm ${REALM}" --max-wait 300

playground container logs --container oracle --wait-for-log "DATABASE IS READY TO USE" --max-wait 900
log "Oracle DB has started!"

log "🔑 Creating the ticket cache the connector will use (oracle.kerberos.cache.file points at it)"
playground container exec --container kdc-server --command "\
  kinit -k -t '/shared/c##connectuser.keytab' -c '${CCACHE}' 'c##connectuser@${REALM}' && \
  chmod 644 '${CCACHE}' && klist -c '${CCACHE}'"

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

log "Setting up Oracle Database Prerequisites, with a Kerberos common user instead of a password"
playground db sql << EOF
     ALTER SESSION SET CONTAINER=CDB\$ROOT;
     CREATE ROLE C##CDC_PRIVS;
     -- no password at all: the user is identified by its Kerberos principal
     CREATE USER "${DB_USER}" IDENTIFIED EXTERNALLY CONTAINER=ALL;
     ALTER USER "${DB_USER}" QUOTA UNLIMITED ON USERS;
     ALTER USER "${DB_USER}" SET CONTAINER_DATA = (CDB\$ROOT, ORCLPDB1) CONTAINER=CURRENT;
     GRANT C##CDC_PRIVS to "${DB_USER}" CONTAINER=ALL;

     GRANT CREATE SESSION TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT EXECUTE ON SYS.DBMS_LOGMNR TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT LOGMINING TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON V_\$LOGMNR_CONTENTS TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON V_\$DATABASE TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON V_\$THREAD TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON V_\$PARAMETER TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON V_\$NLS_PARAMETERS TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON V_\$TIMEZONE_NAMES TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT CONNECT TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON DBA_PDBS TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON CDB_TABLES TO C##CDC_PRIVS CONTAINER=ALL;

     GRANT CREATE TABLE TO "${DB_USER}" container=all;
     GRANT CREATE SEQUENCE TO "${DB_USER}" container=all;
     GRANT CREATE TRIGGER TO "${DB_USER}" container=all;
     GRANT FLASHBACK ANY TABLE TO "${DB_USER}" container=all;

     GRANT SELECT ON V_\$ARCHIVED_LOG TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON V_\$LOG TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON V_\$LOGFILE TO C##CDC_PRIVS CONTAINER=ALL;
     GRANT SELECT ON V_\$INSTANCE to C##CDC_PRIVS CONTAINER=ALL;
     GRANT EXECUTE ON SYS.DBMS_LOGMNR TO C##CDC_PRIVS;
     GRANT EXECUTE ON SYS.DBMS_LOGMNR_D TO C##CDC_PRIVS;

     ALTER SESSION SET CONTAINER=cdb\$root;
     ALTER DATABASE ADD SUPPLEMENTAL LOG DATA;
     ALTER DATABASE ADD SUPPLEMENTAL LOG DATA (ALL) COLUMNS;

     GRANT SELECT ON V_\$INSTANCE to C##CDC_PRIVS;
EOF

###############################################################################
log "🧪 Checking that the Kerberos principal can log in with no password at all"
###############################################################################
playground container exec --container oracle --command "\
  export KRB5CCNAME=/tmp/krb5cc_okinit && \
  \$ORACLE_HOME/bin/okinit -k -t '/shared/c##connectuser.keytab' 'c##connectuser@${REALM}' && \
  echo 'select user as logged_in_as from dual;' | \$ORACLE_HOME/bin/sqlplus -s /@//oracle.kerberos-demo.local:1521/ORCLCDB"

log "Inserting initial data in the schema of the Kerberos user"
playground db sql --database ORCLPDB1 << EOF
     CREATE TABLE "${DB_USER}".CUSTOMERS (
          id NUMBER(10) GENERATED BY DEFAULT ON NULL AS IDENTITY (START WITH 42) NOT NULL PRIMARY KEY,
          first_name VARCHAR(50),
          last_name VARCHAR(50),
          email VARCHAR(50),
          gender VARCHAR(50),
          club_status VARCHAR(20),
          comments VARCHAR(90)
     );
     INSERT INTO "${DB_USER}".CUSTOMERS (first_name, last_name, email, gender, club_status, comments) VALUES ('Rica', 'Blaisdell', 'rblaisdell0@rambler.ru', 'Female', 'bronze', 'Universal optimal hierarchy');
     INSERT INTO "${DB_USER}".CUSTOMERS (first_name, last_name, email, gender, club_status, comments) VALUES ('Ruthie', 'Brockherst', 'rbrockherst1@ow.ly', 'Female', 'platinum', 'Reverse-engineered tangible interface');
     INSERT INTO "${DB_USER}".CUSTOMERS (first_name, last_name, email, gender, club_status, comments) VALUES ('Mariejeanne', 'Cocci', 'mcocci2@techcrunch.com', 'Female', 'bronze', 'Multi-tiered bandwidth-monitored capability');
     COMMIT;
     exit;
EOF

log "Creating Oracle CDC source connector with Kerberos authentication"
# oracle.username and oracle.password are empty: the connector authenticates with the ticket cache.
# table.topic.name.template leaves the schema name out on purpose: here the schema is the Kerberos
# principal, and its # and @ are not valid in a Kafka topic name (the connector silently turns them
# into _, giving ORCLPDB1.C__CONNECTUSER_EXAMPLE.COM.CUSTOMERS).
playground connector create-or-update --connector cdc-oracle21-source-pdb-kerberos << EOF
{
     "connector.class": "io.confluent.connect.oracle.cdc.OracleCdcSourceConnector",
     "tasks.max": 1,
     "key.converter": "io.confluent.connect.avro.AvroConverter",
     "key.converter.schema.registry.url": "http://schema-registry:8081",
     "value.converter": "io.confluent.connect.avro.AvroConverter",
     "value.converter.schema.registry.url": "http://schema-registry:8081",
     "confluent.license": "",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1",
     "oracle.server": "oracle.kerberos-demo.local",
     "oracle.port": 1521,
     "oracle.sid": "ORCLCDB",
     "oracle.pdb.name": "ORCLPDB1",
     "oracle.username": "",
     "oracle.password": "",
     "oracle.kerberos.cache.file": "${CCACHE}",
     "start.from": "snapshot",
     "redo.log.topic.name": "redo-log-topic",
     "redo.log.consumer.bootstrap.servers": "broker:9092",
     "table.inclusion.regex": "ORCLPDB1[.].*[.]CUSTOMERS",
     "table.topic.name.template": "oracle-cdc-\${tableName}",
     "numeric.mapping": "best_fit",
     "oracle.dictionary.mode": "auto",
     "topic.creation.groups": "redo",
     "topic.creation.redo.include": "redo-log-topic",
     "topic.creation.redo.replication.factor": 1,
     "topic.creation.redo.partitions": 1,
     "topic.creation.redo.cleanup.policy": "delete",
     "topic.creation.redo.retention.ms": 1209600000,
     "topic.creation.default.replication.factor": 1,
     "topic.creation.default.partitions": 1,
     "topic.creation.default.cleanup.policy": "delete",
     "use.transaction.begin.for.mining.session": "true"
}
EOF

log "Waiting for the connector to read the existing rows"
playground topic consume --topic oracle-cdc-CUSTOMERS --min-expected-messages 3 --timeout 180

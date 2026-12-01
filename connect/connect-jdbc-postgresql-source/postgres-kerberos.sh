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

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.kerberos.yml"

log "⏳ Waiting for the KDC to create the realm and export the keytabs"
playground container logs --container kdc-server --wait-for-log "✅ KDC ready for realm ${REALM}" --max-wait 300

log "🔑 The database service keytab holds the postgres/<host> principal"
playground container exec --container kdc-server --command "klist -ke /shared/postgres.keytab"

log "🔧 Kerberos on the database side: pg_hba.conf and krb_server_keyfile (set by kerberos/init-kerberos.sh)"
playground container exec --container postgres --command "head -1 \$PGDATA/pg_hba.conf; grep krb_server_keyfile \$PGDATA/postgresql.conf"

log "Creating the connectuser role (no password: it can only log in with Kerberos) and the CUSTOMERS table"
playground db sql << 'EOF'
CREATE ROLE connectuser LOGIN;
CREATE TABLE CUSTOMERS (
        id SERIAL PRIMARY KEY,
        first_name VARCHAR(50),
        last_name VARCHAR(50),
        email VARCHAR(50)
);
INSERT INTO CUSTOMERS (first_name, last_name, email) VALUES ('Bob', 'Smith', 'bob@acme.com');
INSERT INTO CUSTOMERS (first_name, last_name, email) VALUES ('Alice', 'Jones', 'alice@acme.com');
INSERT INTO CUSTOMERS (first_name, last_name, email) VALUES ('Carol', 'Brown', 'carol@acme.com');
GRANT SELECT ON CUSTOMERS TO connectuser;
EOF

log "Creating JDBC PostgreSQL source connector with Kerberos authentication"
# no connection.password: pgjdbc gets a ticket for postgres/postgres.kerberos-demo.local with the JAAS
# entry pgjdbc (keytab of connectuser), see kerberos/connect-jaas.conf
playground connector create-or-update --connector postgres-source-kerberos << EOF
{
     "connector.class": "io.confluent.connect.jdbc.JdbcSourceConnector",
     "tasks.max": "1",
     "connection.url": "jdbc:postgresql://postgres.kerberos-demo.local:5432/postgres?gsslib=gssapi&jaasApplicationName=pgjdbc&kerberosServerName=postgres",
     "connection.user": "connectuser",
     "table.whitelist": "customers",
     "mode": "incrementing",
     "incrementing.column.name": "id",
     "topic.prefix": "postgres-",
     "validate.non.null": "false",
     "errors.log.enable": "true",
     "errors.log.include.messages": "true"
}
EOF

log "Verifying topic postgres-customers"
playground topic consume --topic postgres-customers --min-expected-messages 3 --timeout 60

log "🧪 Checking that the connection of the connector is authenticated with Kerberos (pg_stat_gssapi)"
playground db sql > /tmp/result.log 2>&1 << 'EOF'
SELECT a.usename, g.gss_authenticated, g.principal, g.encrypted FROM pg_stat_gssapi g JOIN pg_stat_activity a USING (pid) WHERE a.usename = 'connectuser';
EOF
cat /tmp/result.log
grep "connectuser@${REALM}" /tmp/result.log

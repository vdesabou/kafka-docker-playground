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

REALM="EXAMPLE.COM"

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.kerberos.yml"

log "⏳ Waiting for the KDC to create the realm and export the keytabs"
playground container logs --container kdc-server --wait-for-log "✅ KDC ready for realm ${REALM}" --max-wait 300

log "🔑 The database service keytab holds the postgres/<host> principal"
playground container exec --container kdc-server --command "klist -ke /shared/postgres.keytab"

log "🔧 Kerberos on the database side: pg_hba.conf and krb_server_keyfile (set by connect/connect-jdbc-postgresql-source/kerberos/init-kerberos.sh)"
# the gss line has "all" in its database column: it also matches the logical replication connection,
# which names a database (the "replication" keyword only matches physical replication)
playground container exec --container postgres --command "head -1 \$PGDATA/pg_hba.conf; grep krb_server_keyfile \$PGDATA/postgresql.conf"

log "Creating the connectuser role (no password: it can only log in with Kerberos, REPLICATION for the slot), the CUSTOMERS table and its publication"
playground db sql << 'EOF'
CREATE ROLE connectuser LOGIN REPLICATION;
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
CREATE PUBLICATION dbz_publication FOR TABLE CUSTOMERS;
EOF

log "Creating Debezium PostgreSQL source connector with Kerberos authentication"
# no database.password: the database.* keys that are not Debezium options (gsslib, jaasApplicationName,
# kerberosServerName) are passed to pgjdbc, for the snapshot connection and the replication connection
playground connector create-or-update --connector debezium-postgres-source-kerberos << EOF
{
    "connector.class": "io.debezium.connector.postgresql.PostgresConnector",
    "tasks.max": "1",
    "database.hostname": "postgres.kerberos-demo.local",
    "database.port": "5432",
    "database.user": "connectuser",
    "database.dbname": "postgres",
    "database.gsslib": "gssapi",
    "database.jaasApplicationName": "pgjdbc",
    "database.kerberosServerName": "postgres",
    "topic.prefix": "asgard",
    "plugin.name": "pgoutput",
    "publication.name": "dbz_publication",
    "publication.autocreate.mode": "disabled",
    "table.include.list": "public.customers",
    "key.converter": "io.confluent.connect.avro.AvroConverter",
    "key.converter.schema.registry.url": "http://schema-registry:8081",
    "value.converter": "io.confluent.connect.avro.AvroConverter",
    "value.converter.schema.registry.url": "http://schema-registry:8081"
}
EOF

log "Verifying the 3 snapshot records in topic asgard.public.customers"
playground topic consume --topic asgard.public.customers --min-expected-messages 3 --timeout 60

log "Inserting a row after the snapshot: it is captured through the replication connection"
playground db sql << 'EOF'
INSERT INTO CUSTOMERS (first_name, last_name, email) VALUES ('Dave', 'Miller', 'dave@acme.com');
EOF

log "Verifying the streamed record (op c) in topic asgard.public.customers"
playground topic consume --topic asgard.public.customers --min-expected-messages 4 --timeout 60 > /tmp/result.log 2>&1
cat /tmp/result.log
grep "Dave" /tmp/result.log

log "🧪 Checking that the connections of the connector, the walsender of the replication connection included, are authenticated with Kerberos (pg_stat_gssapi)"
playground db sql > /tmp/result.log 2>&1 << 'EOF'
SELECT a.backend_type, a.usename, g.gss_authenticated, g.principal, g.encrypted FROM pg_stat_gssapi g JOIN pg_stat_activity a USING (pid) WHERE a.usename = 'connectuser';
EOF
cat /tmp/result.log
grep -E "walsender .*\| t .*connectuser@${REALM}" /tmp/result.log

log "🧪 The replication slot is active, opened by the Kerberos replication connection"
playground db sql << 'EOF'
SELECT slot_name, plugin, active FROM pg_replication_slots;
EOF

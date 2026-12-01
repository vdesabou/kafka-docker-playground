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
# same KDC, PostgreSQL and Connect setup as connect/connect-jdbc-postgresql-source/postgres-kerberos.sh
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.kerberos.yml"

log "⏳ Waiting for the KDC to create the realm and export the keytabs"
playground container logs --container kdc-server --wait-for-log "✅ KDC ready for realm ${REALM}" --max-wait 300

log "🔧 Kerberos on the database side: pg_hba.conf and krb_server_keyfile (set by kerberos/init-kerberos.sh)"
playground container exec --container postgres --command "head -1 \$PGDATA/pg_hba.conf; grep krb_server_keyfile \$PGDATA/postgresql.conf"

log "Creating the connectuser role (no password: it can only log in with Kerberos), allowed to create the table"
playground db sql << 'EOF'
CREATE ROLE connectuser LOGIN;
GRANT CREATE ON SCHEMA public TO connectuser;
EOF

log "Creating JDBC PostgreSQL sink connector with Kerberos authentication"
# no connection.password: pgjdbc gets a ticket for postgres/postgres.kerberos-demo.local with the JAAS
# entry pgjdbc (keytab of connectuser), see connect/connect-jdbc-postgresql-source/kerberos/connect-jaas.conf
playground connector create-or-update --connector postgres-sink-kerberos << EOF
{
     "connector.class": "io.confluent.connect.jdbc.JdbcSinkConnector",
     "tasks.max": "1",
     "connection.url": "jdbc:postgresql://postgres.kerberos-demo.local:5432/postgres?gsslib=gssapi&jaasApplicationName=pgjdbc&kerberosServerName=postgres",
     "connection.user": "connectuser",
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

playground db wait-for-rows --table orders --min-expected-rows 3

log "Show content of orders table:"
playground db sql << 'EOF'
SELECT * FROM orders;
EOF

log "🧪 Checking that the connection of the connector is authenticated with Kerberos (pg_stat_gssapi)"
playground db sql > /tmp/result.log 2>&1 << 'EOF'
SELECT a.usename, g.gss_authenticated, g.principal, g.encrypted FROM pg_stat_gssapi g JOIN pg_stat_activity a USING (pid) WHERE a.usename = 'connectuser';
EOF
cat /tmp/result.log
grep "connectuser@${REALM}" /tmp/result.log

log "🧪 The table belongs to the Kerberos user that the connector logged in as"
playground db sql << 'EOF'
SELECT tablename, tableowner FROM pg_tables WHERE tablename = 'orders';
EOF

#!/bin/bash
# Run once by the postgres image entrypoint (/docker-entrypoint-initdb.d), after initdb and before the
# server starts for good, so no restart is needed. Also mounted by connect/connect-jdbc-postgresql-sink and
# connect/connect-debezium-postgresql-source (Kerberos variants).
set -e

# the first matching line of pg_hba.conf wins: Kerberos (gss) for connectuser, before the
# "host all all all scram-sha-256" line the image appends. include_realm=0 maps the principal
# connectuser@EXAMPLE.COM to the database role connectuser.
sed -i "1i host all connectuser all gss include_realm=0 krb_realm=EXAMPLE.COM" "$PGDATA/pg_hba.conf"

# the keytab of the service principal postgres/postgres.kerberos-demo.local@EXAMPLE.COM, exported by the KDC
echo "krb_server_keyfile = '/shared/postgres.keytab'" >> "$PGDATA/postgresql.conf"

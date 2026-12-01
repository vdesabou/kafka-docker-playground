# JDBC PostgreSQL source connector

## Objective

Quickly test the [JDBC Source](https://docs.confluent.io/kafka-connectors/jdbc/current/source-connector/overview.html) connector with PostgreSQL.

## Prerequisites

With CP 8.x, the JDBC connector version must be 10.8.0 or later (the scripts exit with code 111 otherwise).

## How to run

```bash
playground run -f postgres.sh
```

| Script | Description |
| --- | --- |
| `postgres.sh` | No SSL, PostgreSQL 15 |
| `postgres-ssl.sh` | SSL encryption with server certificate verification (`sslmode=verify-full`), custom PostgreSQL 10 image |
| `postgres-mtls.sh` | SSL encryption + mutual TLS: the client authenticates with a certificate instead of a password |
| `postgres-kerberos.sh` | Kerberos (GSSAPI) authentication against an MIT KDC, no database password ([details](#kerberos-setup-details)) |
| `postgres-orders.sh` | No SSL, a table of your own: an `orders` table with its own benchmark load, [`benchmark-load-orders.bash`](benchmark-load-orders.bash) (see below) |

With `--enable-sql-datagen`, `playground run` injects rows in the `CUSTOMERS` table for 10 minutes once the example succeeded (see [Benchmark](#benchmark)):

```bash
playground run -f postgres.sh --enable-sql-datagen

# inject rows for 2 minutes only
SQL_DATAGEN_DURATION=2 playground run -f postgres.sh --enable-sql-datagen
```

## What the script does

1. SSL / mTLS variants only: generates a root CA and the PostgreSQL server certificate (plus a client certificate for mTLS) with `openssl`, and builds a PostgreSQL image with SSL enabled (see below).
2. Starts the environment with a `postgres` container.
3. Creates the `CUSTOMERS` table (`id` SERIAL, `update_ts` maintained by a `BEFORE UPDATE` trigger), inserts 20 rows, then one more.
4. Creates the source connector (`postgres-source`, `postgres-source-ssl` or `postgres-source-mtls`) in `timestamp+incrementing` mode on `update_ts` / `id`, with `topic.prefix=postgres-`.
5. Verifies that records land in topic `postgres-customers` with `playground topic consume`.
6. `postgres.sh` only: waits for the 21 records with `playground topic wait-for-records`, then compares each row of table `customers` with its record in topic `postgres-customers` with `playground connector reconcile --connector postgres-source`, which fails the example when a row is missing, duplicated or different.

`postgres-kerberos.sh` also starts a `kdc-server` container (MIT KDC), creates the passwordless `connectuser` role and a 3-row `CUSTOMERS` table, creates `postgres-source-kerberos` in `incrementing` mode, verifies the 3 records in topic `postgres-customers` and checks in `pg_stat_gssapi` that the connector logged in with Kerberos (see [Kerberos setup details](#kerberos-setup-details)).

`postgres-orders.sh` creates an `orders` table instead (3 rows), with the connector `postgres-orders-source` in `incrementing` mode on `id`, and verifies topic `postgres-orders`.

## Benchmark

[`benchmark-load.bash`](benchmark-load.bash) loads rows in the `CUSTOMERS` table (created if it does not exist) for [`playground connector benchmark`](https://kafka-docker-playground.io/#/playground%20connector%20benchmark). Once the example is running:

```bash
# time to capture 1M rows inserted in one transaction
playground connector benchmark --nb-records 1000000 --shape bulk

# 100k transactions of one row, then 1M updates of existing rows
playground connector benchmark --nb-records 100000 --shape small-txn
playground connector benchmark --nb-records 1000000 --shape update

# throughput and end-to-end latency (kafka timestamp - create_ts) during 2 minutes while batches of 10k rows are inserted continuously
playground connector benchmark --mode steady --duration 2m --nb-records 10000
```

The connector is paused while the rows are loaded, then resumed, and the benchmark measures the time it takes to produce the records. Results are compared with the previous benchmark of the same shape.

`postgres-orders.sh` reads another table: its load is [`benchmark-load-orders.bash`](benchmark-load-orders.bash), selected with `BENCHMARK_LOAD_SCRIPT` (it inserts rows only, the connector is in `incrementing` mode):

```bash
playground run -f postgres-orders.sh
BENCHMARK_LOAD_SCRIPT=benchmark-load-orders.bash playground connector benchmark --nb-records 1000000
```

This is how a reproduction model loads a table of its own: a `benchmark-load-<ticket>.bash` next to its script, see "A table of your own" in the [documentation](https://kafka-docker-playground.io/#/toolkit-performance?id=a-table-of-your-own-reproduction-models).

`playground run -f postgres.sh --enable-sql-datagen` uses the same load once the example succeeded: one row per transaction (`--shape small-txn`) from 5 parallel sessions for 10 minutes (`SQL_DATAGEN_SESSIONS`, `SQL_DATAGEN_DURATION` in minutes), logging the rows inserted every 30 seconds.

## SSL setup details

### SSL encryption

Create a root certificate authority (CA):

```bash
openssl req -new -x509 -days 365 -nodes -out /tmp/ca.crt -keyout /tmp/ca.key -subj "/CN=root-ca"
```

Generate the PostgreSQL server key and certificate:

```bash
openssl req -new -nodes -out /tmp/server.csr -keyout /tmp/server.key -subj "/CN=postgres"
openssl x509 -req -in /tmp/server.csr -days 365 -CA /tmp/ca.crt -CAkey /tmp/ca.key -CAcreateserial -out /tmp/server.crt
```

Custom image built from `postgres:10` (`ssl/Dockerfile`):

```dockerfile
FROM postgres:10
LABEL "Product"="PostgreSQL (SSL enabled)"
COPY server.key /var/lib/postgresql/server.key
COPY server.crt /var/lib/postgresql/server.crt
COPY ca.crt /var/lib/postgresql/ca.crt
RUN chown postgres /var/lib/postgresql/server.key && \
    chmod 600 /var/lib/postgresql/server.key
```

Enable SSL (`my-postgres.conf`):

```text
ssl = on
ssl_cert_file = '/var/lib/postgresql/server.crt'
ssl_key_file = '/var/lib/postgresql/server.key'
ssl_ca_file = '/var/lib/postgresql/ca.crt'
```

Force SSL (`pg_hba.conf`):

```text
hostssl all all all md5
```

Connection URL:

```json
"connection.url": "jdbc:postgresql://postgres/postgres?user=myuser&password=mypassword&sslmode=verify-full&sslrootcert=/tmp/ca.crt"
```

### SSL encryption + mutual TLS

Generate the client key and certificate. The key must be converted to PKCS#8 DER, otherwise the driver fails (see [this thread](https://coderanch.com/t/706596/databases/Connection-string-ssl-client-certificate)):

```bash
openssl req -new -nodes -out /tmp/client.csr -keyout /tmp/client.key -subj "/CN=myuser"
openssl x509 -req -in /tmp/client.csr -days 365 -CA /tmp/ca.crt -CAkey /tmp/ca.key -CAcreateserial -out /tmp/client.crt
openssl pkcs8 -topk8 -outform DER -in /tmp/client.key -out /tmp/client.key.pk8 -nocrypt
```

Force certificate authentication (`pg_hba.conf`):

```text
hostssl all all all cert clientcert=1
```

Connection URL:

```json
"connection.url": "jdbc:postgresql://postgres/postgres?user=myuser&sslmode=verify-full&sslrootcert=/tmp/ca.crt&sslcert=/tmp/client.crt&sslkey=/tmp/client.key.pk8"
```

## Kerberos setup details

`postgres-kerberos.sh` (and `postgres-sink-kerberos.sh` in `connect/connect-jdbc-postgresql-sink`, `debezium-postgres-source-kerberos.sh` in `connect/connect-debezium-postgresql-source`, which reuse the files of `kerberos/`) authenticates the connector with Kerberos (GSSAPI) instead of a database password:

```json
"connection.url": "jdbc:postgresql://postgres.kerberos-demo.local:5432/postgres?gsslib=gssapi&jaasApplicationName=pgjdbc&kerberosServerName=postgres",
"connection.user": "connectuser"
```

There is no `connection.password`. `gsslib`, `jaasApplicationName` and `kerberosServerName` are [PostgreSQL JDBC driver properties](https://jdbc.postgresql.org/documentation/use/#connection-parameters) (the last two are the defaults, they are set for clarity). The driver asks for a ticket for `<kerberosServerName>/<host of the URL>`, so the URL must use the host name of the service principal, not an alias or an IP address.

A plain MIT KDC is enough, the same image as `connect/connect-jdbc-oracle19-source` (`kerberos/kdc-server/` of that folder). It creates two principals and exports their keytabs and `krb5.conf` to a volume shared with the other containers:

| Principal | Used by |
| --- | --- |
| `postgres/postgres.kerberos-demo.local@EXAMPLE.COM` | the database, through `krb_server_keyfile` |
| `connectuser@EXAMPLE.COM` | the connector, through the JAAS entry `pgjdbc` |

The database side ([`kerberos/init-kerberos.sh`](kerberos/init-kerberos.sh), run once by the image entrypoint) adds one line at the top of `pg_hba.conf`, where the first matching line wins:

```text
host all connectuser all gss include_realm=0 krb_realm=EXAMPLE.COM
```

and points `postgresql.conf` at the service keytab:

```text
krb_server_keyfile = '/shared/postgres.keytab'
```

`include_realm=0` maps the principal `connectuser@EXAMPLE.COM` to the role `connectuser`, created with no password at all:

```sql
CREATE ROLE connectuser LOGIN;
```

On the Connect worker, the driver logs in with JAAS ([`kerberos/connect-jaas.conf`](kerberos/connect-jaas.conf)) and the keytab, so a new TGT is obtained when needed and there is no ticket cache to renew (unlike the Oracle example):

```text
pgjdbc {
  com.sun.security.auth.module.Krb5LoginModule required
  useKeyTab=true
  keyTab="/shared/connectuser.keytab"
  principal="connectuser@EXAMPLE.COM"
  storeKey=true
  doNotPrompt=true;
};
```

```yaml
KAFKA_OPTS: -Djava.security.krb5.conf=/shared/krb5.conf -Djava.security.auth.login.config=/etc/kafka/pgjdbc-jaas.conf
```

The example then checks in `pg_stat_gssapi` that the connection of the connector is authenticated by Kerberos (`gss_authenticated = t`, `principal = connectuser@EXAMPLE.COM`).

> [!NOTE]
> Unlike the Oracle thin driver, pgjdbc works on the Java 25 of CP 8.3 and later: from Java 18 it uses `Subject.current()` / `Subject.callAs()` (checked in pgjdbc 42.7.12, the version bundled with the JDBC connector), not `Subject.getSubject()`.

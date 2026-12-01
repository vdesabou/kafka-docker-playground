# JDBC PostgreSQL sink connector

## Objective

Quickly test the [JDBC Sink](https://docs.confluent.io/kafka-connectors/jdbc/current/sink-connector/overview.html) connector with PostgreSQL.

## Prerequisites

With CP 8.x, the JDBC connector version must be 10.8.0 or later (the scripts exit with code 111 otherwise).

## How to run

```bash
playground run -f postgres-sink.sh
```

| Script | Description |
| --- | --- |
| `postgres-sink.sh` | No SSL, PostgreSQL 15 |
| `postgres-sink-ssl.sh` | SSL encryption with server certificate verification (`sslmode=verify-full`), custom PostgreSQL 10 image |
| `postgres-sink-mtls.sh` | SSL encryption + mutual TLS: the client authenticates with a certificate instead of a password |
| `postgres-sink-kerberos.sh` | Kerberos (GSSAPI) authentication against an MIT KDC, no database password ([details](#kerberos-setup-details)) |

## What the script does

1. SSL / mTLS variants only: generates a root CA and the PostgreSQL server certificate (plus a client certificate for mTLS) with `openssl`, and builds a PostgreSQL image with SSL enabled (see below).
2. Starts the environment with a `postgres` container.
3. Creates the `postgres-sink` connector on topic `orders` with `auto.create=true`.
4. Produces 2 Avro records (`id`, `product`, `quantity`, `price`) to topic `orders` with `playground topic produce`.
5. Runs `SELECT * FROM ORDERS` and checks that the `foo` row is present: `postgres-sink.sh` waits for the 2 rows with `playground db wait-for-rows` and queries with `playground db sql`, the SSL / mTLS variants call `psql`.
6. `postgres-sink.sh` only: compares the records of topic `orders` with the rows of table `orders` with `playground connector reconcile --connector postgres-sink`, which fails the example when a record is lost, duplicated or different.

`postgres-sink-kerberos.sh` also starts a `kdc-server` container (MIT KDC), creates the passwordless `connectuser` role (allowed to create tables in schema `public`), creates `postgres-sink-kerberos` on topic `orders`, produces 3 records, waits for the 3 rows with `playground db wait-for-rows`, checks in `pg_stat_gssapi` that the connector logged in with Kerberos, and shows that table `orders` belongs to `connectuser`.

## Kerberos setup details

`postgres-sink-kerberos.sh` uses the same setup as `postgres-kerberos.sh` of the source example: an MIT KDC, a `gss` line in `pg_hba.conf`, `krb_server_keyfile`, and a JAAS entry `pgjdbc` with the keytab of `connectuser` on the Connect worker. See [Kerberos setup details](../connect-jdbc-postgresql-source/README.md#kerberos-setup-details) of the source example. The connector configuration:

```json
"connection.url": "jdbc:postgresql://postgres.kerberos-demo.local:5432/postgres?gsslib=gssapi&jaasApplicationName=pgjdbc&kerberosServerName=postgres",
"connection.user": "connectuser"
```

With PostgreSQL 15 and later, the role also needs `GRANT CREATE ON SCHEMA public TO connectuser` for `auto.create=true`.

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

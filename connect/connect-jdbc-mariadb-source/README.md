# JDBC MariaDB Source connector

## Objective

Quickly test the [JDBC Source](https://docs.confluent.io/kafka-connectors/jdbc/current/source-connector/overview.html) connector with MariaDB, using the MariaDB JDBC driver (3.2.0).

## Prerequisites

With CP 8.x, the JDBC connector version must be 10.8.0 or later (the script exits with code 111 otherwise).

## How to run

```bash
playground run -f mariadb-jdbc-source.sh
```

| Script | Description |
| --- | --- |
| `mariadb-jdbc-source.sh` | JDBC source in `timestamp+incrementing` mode on a MariaDB table |
| `mariadb-jdbc-source-kerberos.sh` | Kerberos (GSSAPI) authentication against an MIT KDC, no database password ([details](#kerberos-setup-details)) |
| `mariadb-jdbc-source-ssl.sh` | TLS required by the server and by user `user` (`REQUIRE SSL`), server certificate and host name validated ([details](#tls-and-mtls-setup-details)) |
| `mariadb-jdbc-source-mtls.sh` | Same, and the user is authenticated by its client certificate (`REQUIRE SUBJECT ... AND ISSUER ...`) ([details](#tls-and-mtls-setup-details)) |

## What the script does

1. Downloads `mariadb-java-client-3.2.0.jar` if needed and copies it into the JDBC connector `lib` folder.
2. Starts a MariaDB container alongside the plaintext environment.
3. Creates the `CUSTOMERS` table (the columns of the other database examples: `id` auto-increment, `first_name`, `last_name`, `email`, `gender`, `club_status`, `comments`, `create_ts`, `update_ts`) and inserts 2 rows.
4. Creates the `mariadb-source` connector (`mode=timestamp+incrementing` on `update_ts` / `id`, `topic.prefix=mariadb-`).
5. Verifies that 2 records land in topic `mariadb-CUSTOMERS` with `playground topic consume`.

With `--enable-sql-datagen` (`playground run -f mariadb-jdbc-source.sh --enable-sql-datagen`), once the example succeeded, `playground run` injects rows in the `CUSTOMERS` table with [`benchmark-load.bash`](benchmark-load.bash) (the same load as `playground connector benchmark`) for 10 minutes: one row per transaction, from 5 parallel sessions. `SQL_DATAGEN_DURATION` (minutes, default `10`) and `SQL_DATAGEN_SESSIONS` (default `5`) change the duration and the number of sessions.

## TLS and mTLS setup details

`mariadb-jdbc-source-ssl.sh` and `mariadb-jdbc-source-mtls.sh` connect over TLS with the server certificate validated (`sslMode=verify-full`, which also checks the host name), and `mariadb-jdbc-source-mtls.sh` also authenticates with a client certificate.

1. `playground tools cert create` creates in `security/` a CA (`snakeoil-ca-1.crt`), a server certificate for `mariadb` (SANs `mariadb`, `localhost`) and a keystore for `connect` (password `confluent`, certificate subject `/C=US/ST=Ca/L=PaloAlto/O=CONFLUENT/OU=TEST/CN=connect`).
2. [`mariadb-ssl.cnf`](mariadb-ssl.cnf) gives the server its certificate and sets `require_secure_transport=ON` (TCP connections without TLS are refused; the local socket used by `playground db sql` is still allowed). It also turns on `performance_schema` to check the TLS version of the sessions.
3. The user `user` of the connector must use TLS, or present the client certificate:

```sql
-- mariadb-jdbc-source-ssl.sh
ALTER USER 'user'@'%' REQUIRE SSL;
-- mariadb-jdbc-source-mtls.sh
ALTER USER 'user'@'%' REQUIRE SUBJECT '/C=US/ST=Ca/L=PaloAlto/O=CONFLUENT/OU=TEST/CN=connect' AND ISSUER '/CN=ca1.test.confluent.io/OU=TEST/O=CONFLUENT/L=PaloAlto/ST=Ca/C=US';
```

4. The TLS options of the MariaDB driver (Connector/J 3.2.0) are in the JDBC URL. `serverSslCert` takes the CA certificate in PEM (mounted as `/tmp/ca.pem` in the `connect` container), `keyStore` the client keystore:

```json
"connection.url": "jdbc:mariadb://mariadb:3306/db?user=user&password=password&sslMode=verify-full&serverSslCert=/tmp/ca.pem"
"connection.url": "jdbc:mariadb://mariadb:3306/db?user=user&password=password&sslMode=verify-full&serverSslCert=/tmp/ca.pem&keyStore=/tmp/keystore.jks&keyStorePassword=confluent"
```

5. At the end, the script checks in `performance_schema` that the sessions of `user` use TLS:

```text
user	host	tls_version
user	<connect ip>:<port>	TLSv1.3
```

The queries of the script run as `root` through the local socket, because `user` cannot log in without TLS (or without the certificate) any more.

The connector opens a connection when its configuration is validated, so these errors are returned at creation (`Connector configuration is invalid and contains the following 1 error(s):`), with the mTLS setup:

| `connection.url` | Error |
| --- | --- |
| no `keyStore` | `Could not connect to database. (conn=12) Access denied for user 'user'@'<connect ip>' (using password: YES)`: nothing says that the client certificate is missing |
| no `serverSslCert` | `Could not connect to database. (conn=11) Could not connect to mariadb:3306 : (certificate_unknown) PKIX path building failed: sun.security.provider.certpath.SunCertPathBuilderException: unable to find valid certification path to requested target` |

## Kerberos setup details

`mariadb-jdbc-source-kerberos.sh` authenticates the connector with Kerberos (GSSAPI) instead of a database password:

```json
"connection.url": "jdbc:mariadb://mariadb.kerberos-demo.local:3306/db?user=connectuser&useSSL=false"
```

There is no password. The account is defined with the `gssapi` authentication plugin only, so it has no
password at all and can only log in with Kerberos:

```sql
CREATE USER 'connectuser'@'%' IDENTIFIED VIA gssapi USING 'connectuser@EXAMPLE.COM';
```

The principal is mapped to the MariaDB user of the same name (`connectuser@EXAMPLE.COM` is the user
`connectuser`), and `USING` also checks the realm. `SHOW CREATE USER` and `information_schema.processlist`
are checked at the end.

A plain MIT KDC is enough, the same image as `connect/connect-jdbc-oracle19-source` (`kerberos/kdc-server/` of
that folder, with `SERVICE_NAME=mariadb`). It creates two principals and exports their keytabs and `krb5.conf` to
a volume shared with the other containers:

| Principal | Used by |
| --- | --- |
| `mariadb/mariadb.kerberos-demo.local@EXAMPLE.COM` | the database, through `gssapi_keytab_path` / `gssapi_principal_name` |
| `connectuser@EXAMPLE.COM` | the connector, through the JAAS entry `Krb5ConnectorContext` |

The official `mariadb` image ships the Kerberos client library but **not** the server plugin `auth_gssapi`: it is in
the separate package `mariadb-plugin-gssapi-server`, so the example builds a small image on top of it
([`kerberos/mariadb/Dockerfile`](../connect-jdbc-mariadb-source/kerberos/mariadb/Dockerfile)) with
[`gssapi.cnf`](../connect-jdbc-mariadb-source/kerberos/mariadb/gssapi.cnf):

```ini
[mariadb]
plugin_load_add = auth_gssapi
gssapi_keytab_path = /shared/mariadb.keytab
gssapi_principal_name = mariadb/mariadb.kerberos-demo.local@EXAMPLE.COM
```

`gssapi_keytab_path` and `gssapi_principal_name` are not dynamic, so they are set at startup, and the container waits
for the KDC to have exported the keytab before it starts. The host name of the URL has to match the service
principal, so the database is reached as `mariadb.kerberos-demo.local`.

> [!IMPORTANT]
> **The Kerberos scripts use MariaDB Connector/J 3.5.11, not the 3.2.0 of the other scripts of this folder.** With 3.2.0
> the connector fails to validate with `Could not connect to database. GSS-API authentication exception`, caused by
> `GSSException: Defective token detected (Mechanism level: GSSHeader did not find the right tag)`: the server plugin is
> loaded and the account exists, the failure is in the GSSAPI exchange of the old driver. 3.5.11 completes it, and
> it also works on the Java 25 of the Connect image of CP 8.3 and later (it uses `Subject.callAs`, where the Oracle and
> Microsoft SQL Server drivers need the worker switched to JDK 21), so `playground container change-jdk` is not needed.
> The scripts remove any other MariaDB driver from the `lib` folder of the JDBC connector before copying theirs: two versions
> on the classpath make the connector pick one at random.

On the Connect worker, MariaDB Connector/J logs in with JAAS, with an entry named `Krb5ConnectorContext`
([`kerberos/connect-jaas.conf`](../connect-jdbc-mariadb-source/kerberos/connect-jaas.conf)) and the keytab, so a new
TGT is obtained when needed and there is no ticket cache to renew:

```text
Krb5ConnectorContext {
  com.sun.security.auth.module.Krb5LoginModule required
  useKeyTab=true
  keyTab="/shared/connectuser.keytab"
  principal="connectuser@EXAMPLE.COM"
  storeKey=true
  doNotPrompt=true;
};
```

```yaml
KAFKA_OPTS: -Djava.security.krb5.conf=/shared/krb5.conf -Djava.security.auth.login.config=/etc/kafka/mariadb-jaas.conf
```

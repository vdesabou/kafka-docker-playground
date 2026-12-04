# Debezium MariaDB source connector

## Objective

Quickly test the [Debezium MariaDB](https://debezium.io/documentation/reference/3.1/connectors/mariadb.html) connector.

The connector plugin is downloaded from Maven Central (default version `3.7.1`, override with `--connector-tag`, e.g. `--connector-tag 3.6.4`). Only the requested version is extracted and copied to the plugin folder. Versions 3.0.x fail on CP 8.4.1 with `java.lang.NoClassDefFoundError: org/apache/kafka/common/utils/Sanitizer`.

## Prerequisites

With CP 8.x, the minimal supported connector version is `3.0.0` (the script exits with code 111 otherwise).

## How to run

```bash
playground run -f debezium-mariadb-source.sh
```

| Script | Description |
| --- | --- |
| `debezium-mariadb-source.sh` | Debezium MariaDB connector capturing changes from a MariaDB database |
| `debezium-mariadb-source-ssl.sh` | TLS with server certificate and host name verification (`database.ssl.mode=verify-full`), user created with `REQUIRE SSL` |
| `debezium-mariadb-source-mtls.sh` | Mutual TLS: the connector also presents a client certificate (`database.ssl.keystore`), user created with `REQUIRE SUBJECT ... AND ISSUER ...` |

## What the script does

`debezium-mariadb-source.sh`:

1. Downloads the Debezium MariaDB connector plugin and starts the environment with a MariaDB container.
2. Creates table `CUSTOMERS` in database `mydb` and inserts two rows.
3. Creates the `debezium-mariadb-source` connector (`io.debezium.connector.mariadb.MariaDbConnector`) with a `RegexRouter` SMT replacing dots with underscores in topic names.
4. Verifies that topic `server1_mydb_CUSTOMERS` contains the 2 records with `playground topic consume`.

`debezium-mariadb-source-ssl.sh` and `debezium-mariadb-source-mtls.sh`:

1. Generate a CA (`snakeoil-ca-1.crt`), a server certificate for `mariadb` (SAN `mariadb`) and a keystore / truststore for `connect` in `security/` with `playground tools cert create`.
2. Start MariaDB with [`mariadb-ssl.cnf`](./mariadb-ssl.cnf): `ssl_ca`, `ssl_cert`, `ssl_key` and `require_secure_transport=ON`, so unencrypted TCP connections are refused (and `performance_schema=ON`, off by default in MariaDB, for the check of step 5).
3. Require TLS for user `debezium`: `ALTER USER 'debezium'@'%' REQUIRE SSL` (SSL), or a client certificate with a given subject and issuer: `REQUIRE SUBJECT '/C=US/ST=Ca/L=PaloAlto/O=CONFLUENT/OU=TEST/CN=connect' AND ISSUER '/CN=ca1.test.confluent.io/OU=TEST/O=CONFLUENT/L=PaloAlto/ST=Ca/C=US'` (mTLS).
4. Create the connector with `database.ssl.mode=verify-full` (the server certificate must be signed by the CA of the truststore and match the host name), plus the keystore for mTLS:

   ```json
   "database.ssl.mode": "verify-full",
   "database.ssl.truststore": "/tmp/truststore.jks",
   "database.ssl.truststore.password": "confluent",
   "database.ssl.keystore": "/tmp/keystore.jks",
   "database.ssl.keystore.password": "confluent"
   ```

   > [!IMPORTANT]
   > The MariaDB connector does not take the MySQL values: its `database.ssl.mode` values are `disable`, `trust`, `verify-ca` and `verify-full` (with dashes), the modes of the MariaDB JDBC driver. A MySQL config copied as is is rejected: `The 'database.ssl.mode' value is invalid: Value must be one of trust, disable, verify-ca, verify-full` (checked with `verify_identity` and plugin 3.7.1).
5. Verify topic `server1_mydb_CUSTOMERS`, then check in `performance_schema.status_by_thread` that the connections of user `debezium` use TLS (`Ssl_version` `TLSv1.x`).

With `--enable-sql-datagen` (`playground run -f debezium-mariadb-source.sh --enable-sql-datagen`), once the example succeeded, `playground run` injects rows in the `CUSTOMERS` table of `mydb` with [`benchmark-load.bash`](benchmark-load.bash) (the same load as `playground connector benchmark`) for 10 minutes: one row per transaction, from 5 parallel sessions, logging the rows inserted every 30 seconds. `SQL_DATAGEN_DURATION` (minutes, default `10`) and `SQL_DATAGEN_SESSIONS` (default `5`) change the duration and the number of sessions.

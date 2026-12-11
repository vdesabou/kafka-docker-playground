# JDBC Snowflake Sink connector

## Objective

Quickly test the [JDBC Sink](https://docs.confluent.io/kafka-connectors/jdbc/current/sink-connector/overview.html) connector with Snowflake, using the Snowflake JDBC driver (3.28.0 by default, `SNOWFLAKE_JDBC_VERSION` to change it) and key pair authentication.

## Prerequisites

> `playground account snowflake setup` validates and stores the Snowflake login (account identifier from the account URL or any form, user, password), see [Snowflake examples: set up an account](https://kafka-docker-playground.io/#/snowflake). `playground account snowflake check` verifies it, with the roles and the edition.

### Register a trial account

Go to [Snowflake](https://www.snowflake.com) and register an account. You'll receive an email to set up your account and access a 30-day trial instance.

| Variable | Description |
| --- | --- |
| `SNOWFLAKE_ACCOUNT_NAME` | Account identifier, as in `https://<SNOWFLAKE_ACCOUNT_NAME>.snowflakecomputing.com` (may include the region, e.g. `xy12345.eu-west-1`) |
| `SNOWFLAKE_USERNAME` | Admin user, used to create the database, role, warehouse and user |
| `SNOWFLAKE_PASSWORD` | Password of `SNOWFLAKE_USERNAME` |

With CP 8.x, the JDBC connector version must be 10.8.0 or later (the script exits with code 111 otherwise).

## How to run

```bash
export SNOWFLAKE_ACCOUNT_NAME="<account name>"
export SNOWFLAKE_USERNAME="<username>"
export SNOWFLAKE_PASSWORD="<password>"
playground run -f jdbc-snowflake-sink.sh
```

| Script | Description |
| --- | --- |
| `jdbc-snowflake-sink.sh` | JDBC sink writing Avro records (a string and a timestamp) into an existing Snowflake table |

| Variable | Default | Description |
| --- | --- | --- |
| `SNOWFLAKE_JDBC_VERSION` | `3.28.0` | Snowflake JDBC driver copied into the JDBC connector `lib` folder |
| `SNOWFLAKE_SESSION_TIMEZONE` | `UTC` | `TIMEZONE` of the Snowflake session of the connector (`connection.url`): with `America/Los_Angeles`, the example fails because the timestamps are written 8 hours early (see [Caveats](#caveats)) |

## What the script does

1. Downloads `snowflake-jdbc-<SNOWFLAKE_JDBC_VERSION>.jar` and copies it into the JDBC connector `lib` folder (removing any other `snowflake-jdbc-*.jar` there).
2. Generates an encrypted RSA private key (`snowflake_key.p8`, PBE-SHA1-RC4-128) and its public key.
3. With `snowsql`, (re)creates a database, a role, an XSMALL warehouse and a user (with the RSA public key), all with names unique to your environment.
4. Starts the environment (with `KAFKA_OPTS=--add-opens=java.base/java.nio=ALL-UNNAMED` on the connect worker), creates table `FOO (F1 string, UPDATE_TS TIMESTAMP_NTZ)` and produces 10 Avro records to topic `FOO`, with `UPDATE_TS` = `2026-01-01T12:00:00Z` (`timestamp-millis`).
5. Creates the `jdbc-snowflake-sink` connector (`auto.create=false`, `db.timezone=UTC`, `TIMEZONE=UTC` in `connection.url`, key pair authentication with `private_key_file=/tmp/snowflake_key.p8`).
6. Waits for the 10 rows, exports them (`to_json(object_construct(*))`, one json object per line) and compares them with the topic with `playground connector reconcile --rows-file`: a lost, duplicated or different record (a shifted `UPDATE_TS` included) makes the example fail.

## Caveats

The JDBC connector has no Snowflake dialect, so the generic dialect is used. Checked with CP 8.4.1 (JDK 25), JDBC connector 10.9.10 and driver 3.28.0; see also the [Caveats of the JDBC Snowflake Source example](../connect-jdbc-snowflake-source/README.md#caveats):

* **Java 17 and later need `--add-opens=java.base/java.nio=ALL-UNNAMED`** in `KAFKA_OPTS` (set in `docker-compose.plaintext.yml`): the driver reads query results in the Arrow format. The other way out is `&JDBC_QUERY_RESULT_FORMAT=JSON` in `connection.url`.

* **Run the connector session in UTC: add `&TIMEZONE=UTC` to `connection.url`** (or set `TIMEZONE` on the connector user) and keep `db.timezone=UTC`. The driver binds the timestamps of the records as `TIMESTAMP_LTZ` (Snowflake `CLIENT_TIMESTAMP_TYPE_MAPPING` default), and Snowflake stores an `LTZ` value in a `TIMESTAMP_NTZ` column as its wall-clock time in the session time zone (`TIMEZONE`, `America/Los_Angeles` by default). With `SNOWFLAKE_SESSION_TIMEZONE=America/Los_Angeles playground run -f jdbc-snowflake-sink.sh`, a record with `2026-01-01T12:00:00Z` is written as `2026-01-01 04:00:00.000`, and `playground connector reconcile` reports the 10 records as lost (the rows hold other values).

* **Snowflake JDBC drivers `3.23.0` and `3.23.1`** fail the first connection of a worker with `java.lang.NullPointerException: Cannot invoke "java.io.File.exists()" because "this.cacheFile" is null` when the worker runs as a user without a home folder (random uid, as on OpenShift): [snowflakedb/snowflake-jdbc#2105](https://github.com/snowflakedb/snowflake-jdbc/issues/2105), fixed in `3.23.2`.


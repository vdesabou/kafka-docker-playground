# JDBC Snowflake Source connector

## Objective

Quickly test the [JDBC Source](https://docs.confluent.io/kafka-connectors/jdbc/current/source-connector/overview.html) connector with Snowflake, using the Snowflake JDBC driver and key pair authentication.

Snowflake is not a database supported by the JDBC connector (no Snowflake dialect, driver not shipped): read [Caveats](#caveats) before using it for real.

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
playground run -f jdbc-snowflake-source.sh
```

The Snowflake JDBC driver version is `3.28.0` by default: set `SNOWFLAKE_JDBC_VERSION` to test another one (`SNOWFLAKE_JDBC_VERSION=3.23.2 playground run -f jdbc-snowflake-source.sh`).

| Script | Description |
| --- | --- |
| `jdbc-snowflake-source.sh` | JDBC source in `timestamp+incrementing` mode on a Snowflake table |
| `jdbc-snowflake-source-timestamp-mode.sh` | JDBC source in `timestamp` mode on a table with a block of 1000 rows sharing one timestamp (`batch.max.rows=100`); `SNOWFLAKE_SESSION_TIMEZONE` sets the session time zone (`UTC` by default) |

## What the script does

1. Downloads `snowflake-jdbc-<SNOWFLAKE_JDBC_VERSION>.jar` and copies it into the JDBC connector `lib` folder (removing any other `snowflake-jdbc-*.jar` there).
2. Generates an encrypted RSA private key (`snowflake_key.p8`, PBE-SHA1-RC4-128) and its public key.
3. With `snowsql`, (re)creates a database with schema `MYSCHEMA`, a role, an XSMALL warehouse and a user (with the RSA public key), all with names unique to your environment.
4. Starts the environment (with `KAFKA_OPTS=--add-opens=java.base/java.nio=ALL-UNNAMED` on the connect worker), and creates table `FOO (id, f1, update_ts TIMESTAMP_NTZ default sysdate())` with 3 rows.
5. Creates the `jdbc-snowflake-source` connector on table `FOO` (`mode=timestamp+incrementing` on `UPDATE_TS` / `ID`, `db.timezone=UTC`, `TIMEZONE=UTC` in `connection.url`, `topic.prefix=snowflake-`).
6. Verifies that 3 records land in topic `snowflake-FOO`, inserts a 4th row, exports the rows of the table (`to_json(object_construct(*))`, one json object per line) and compares them with the topic with `playground connector reconcile --rows-file`: a lost, duplicated (row re-sent) or different record makes the example fail.

`jdbc-snowflake-source-timestamp-mode.sh` does the same with `mode=timestamp` (no incrementing column) on a table with 1 row and a block of 1000 rows sharing one timestamp, both from yesterday, then a row of now: with the default `SNOWFLAKE_SESSION_TIMEZONE=UTC`, `playground connector reconcile` finds the 1002 rows once each. With `SNOWFLAKE_SESSION_TIMEZONE=America/Los_Angeles playground run -f jdbc-snowflake-source-timestamp-mode.sh`, it fails: the 1001 rows of yesterday are each 17 times in the topic (re-sent on every poll) and the row of now is lost (see [Caveats](#caveats)).

## Caveats

The JDBC connector has no Snowflake dialect, so the generic dialect is used. Checked with CP 8.4.1 (JDK 25) and JDBC connector 10.9.10 (this example), CP 7.9.5 and JDBC connector 10.9.2, and drivers 3.13.16, 3.14.4, 3.23.1, 3.23.2, 3.24.2, 3.28.0 and 4.4.2:

* **Java 17 and later need `--add-opens=java.base/java.nio=ALL-UNNAMED`** in `KAFKA_OPTS` (set in `docker-compose.plaintext.yml`). The driver reads query results in the Arrow format; without this option every query fails, with drivers 3.23.1 to 4.4.2 on JDK 17 and 21:

  ```log
  net.snowflake.client.jdbc.SnowflakeSQLException: JDBC driver internal error: exception creating result java.lang.ExceptionInInitializerError at net.snowflake.client.jdbc.internal.apache.arrow.memory.unsafe.UnsafeAllocationManager.<clinit>(UnsafeAllocationManager.java:28).
  ```

  (older drivers such as `3.13.16` fail with `Fail to retrieve row count for first arrow chunk: sun.misc.Unsafe or java.nio.DirectByteBuffer.<init>(long, int) not available.`). The other way out is the JSON result format: `&JDBC_QUERY_RESULT_FORMAT=JSON` in `connection.url` (or the `JDBC_QUERY_RESULT_FORMAT` parameter on the user or the account) works without `--add-opens`.

* **Use `TIMESTAMP_NTZ` (or `TIMESTAMP_LTZ`) columns, not `TIMESTAMP_TZ`.** Since driver `3.14`, a `TIMESTAMP_TZ` column is reported as JDBC type `2014` (`TIMESTAMP_WITH_TIMEZONE`), which the generic dialect does not support: the column is left out of the records and cannot be the `timestamp.column.name`.

  ```log
  WARN JDBC type 2014 (TIMESTAMPTZ) not currently supported (io.confluent.connect.jdbc.dialect.GenericDatabaseDialect)
  ```

  `convert_timezone('UTC', <column>)` with **2 arguments returns a `TIMESTAMP_TZ`**, so a view that "converts the timestamps to UTC" that way causes exactly this warning. If a conversion is needed, use the 3-argument form, which returns a `TIMESTAMP_NTZ`: `convert_timezone('<source time zone>', 'UTC', <column>)`.

  | Column | Driver 3.13.16 | Driver 3.14.4 and later |
  | --- | --- | --- |
  | `TIMESTAMP_NTZ`, `TIMESTAMP_LTZ`, `convert_timezone('UTC', 'UTC', ts)` | 93 (`TIMESTAMP`) | 93 (`TIMESTAMP`) |
  | `TIMESTAMP_TZ`, `convert_timezone('UTC', ts)` | 93 (`TIMESTAMP`) | 2014 (not supported) |

* **Run the connector session in UTC: add `&TIMEZONE=UTC` to `connection.url`** (or set `TIMEZONE` on the connector user) and keep `db.timezone=UTC`. The connector binds the bounds of its timestamp queries as `TIMESTAMP_LTZ` (Snowflake `CLIENT_TIMESTAMP_TYPE_MAPPING` default), and Snowflake compares them with a `TIMESTAMP_NTZ` column in the session time zone (`TIMEZONE`, `America/Los_Angeles` by default). Without `TIMEZONE=UTC`, both bounds are shifted by the offset of the session time zone. With `America/Los_Angeles` (in `timestamp` and `timestamp+incrementing` modes): a row is not read before it is 8 hours old, and once read it is re-sent on every poll until a row 8 hours newer is read (`jdbc-snowflake-source-timestamp-mode.sh` with `SNOWFLAKE_SESSION_TIMEZONE=America/Los_Angeles`: 1001 rows of yesterday sent 17 times each in 30 seconds, the row of now not delivered). With a time zone east of UTC, the shift goes the other way, so rows can be skipped. The `TIMESTAMP_NTZ` values must hold UTC times (`sysdate()` rather than `current_timestamp()`, which is a `TIMESTAMP_LTZ` in the session time zone).

* **Snowflake JDBC drivers `3.23.0` and `3.23.1`** fail the first connection of a worker with `java.lang.NullPointerException: Cannot invoke "java.io.File.exists()" because "this.cacheFile" is null` when the worker runs as a user without a home folder (random uid, as on OpenShift): [snowflakedb/snowflake-jdbc#2105](https://github.com/snowflakedb/snowflake-jdbc/issues/2105), fixed in `3.23.2`.

* To read a view instead of a table, add `"table.types": "VIEW"` to the connector config (the default `TABLE` does not find views); in `query` mode, it is not needed.

* Prefer `mode=timestamp+incrementing` (with an id unique among the rows that share a timestamp) to `mode=timestamp`, and keep `connection.attempts` × `connection.backoff.ms` small: the connector opens its first connection while it starts, and while it retries, the connector has no status, cannot be restarted and does not stop (`Connector '<name>' failed to properly shut down, has become unresponsive`).

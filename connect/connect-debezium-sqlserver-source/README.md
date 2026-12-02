# Debezium SQL Server source connector

## Objective

Quickly test the [Debezium SQL Server](https://docs.confluent.io/kafka-connectors/debezium-sqlserver-source/current/overview.html) connector.

## Prerequisites

With CP 8.x, the minimal supported connector version is `2.5.0` (the script exits with code 111 otherwise).

## How to run

```bash
playground run -f debezium-sqlserver-source.sh
```

| Script | Description |
| --- | --- |
| `debezium-sqlserver-source.sh` | Basic example capturing table `dbo.customers` of database `testDB` |
| `debezium-sqlserver-source-ssl.sh` | SQL Server with TLS (self-signed certificate, `database.encrypt=true` with a JKS truststore) |
| `debezium-sqlserver-source-kerberos.sh` | Windows integrated authentication with Kerberos, no database password, against a Samba Active Directory domain ([details](#kerberos-setup-details)) |
| `debezium-sqlserver-source-incremental-snapshot.sh` | Ad hoc incremental snapshot of a newly added table, triggered through the signaling table `dbo.debezium_signal` |
| `debezium-sqlserver-source-incremental-snapshot-kafka-signal.sh` | Same, triggered through the Kafka signal topic `dbz-signals` |
| `debezium-sqlserver-source-standalone-worker.sh` | Connector run with `connect-standalone` inside the `connect` container (`standalone-worker/worker.properties` and `connector.properties`), plaintext environment only |

## What the script does

`debezium-sqlserver-source.sh`:

1. Starts the environment with a SQL Server 2019 container.
2. Creates database `testDB`, enables CDC and creates table `customers` with sample rows.
3. Creates the `debezium-sqlserver-source` connector (`io.debezium.connector.sqlserver.SqlServerConnector`, `topic.prefix` `server1`).
4. Inserts one more row.
5. Verifies that topic `server1.testDB.dbo.customers` contains 5 records with `playground topic consume`.

The incremental snapshot variants then add table `customers2`, update the connector to include it, check that only the newly inserted row is captured, send an `execute-snapshot` signal (insert into `debezium_signal` or `playground topic produce` to `dbz-signals`) and verify that all records are in `server1.testDB.dbo.customers2`.

The SSL variant generates a self-signed certificate (`CN=sqlserver`), imports it into a JKS truststore mounted in the `connect` container at `/tmp/truststore.jks`, and configures `database.trustStore` / `database.trustStorePassword`.

With `--enable-sql-datagen`, `playground run` injects rows in the `dbo.customers` table once the example succeeded, see [Benchmark](#benchmark).

## Benchmark

[`benchmark-load.bash`](benchmark-load.bash) loads rows in the `dbo.customers` table of the example for [`playground connector benchmark`](https://kafka-docker-playground.io/#/playground%20connector%20benchmark). Once the example is running:

```bash
# time to capture 1M rows inserted in one transaction
playground connector benchmark --nb-records 1000000 --shape bulk

# 100k transactions of one row
playground connector benchmark --nb-records 100000 --shape small-txn

# 1M updates of existing rows
playground connector benchmark --nb-records 1000000 --shape update

# insert, update, then delete the same 500k rows: one drain per phase, compared in the summary and the report
# each deleted row gives a delete event and a tombstone (tombstones.on.delete, default true)
playground connector benchmark --nb-records 500000 --shape bulk,update,delete
```

The connector is paused while the rows are loaded, then resumed, and the benchmark measures the time it takes to produce the records.

`playground run -f debezium-sqlserver-source.sh --enable-sql-datagen` uses the same load once the example succeeded: one row per transaction (`--shape small-txn`) from 5 parallel sessions for 10 minutes (`SQL_DATAGEN_SESSIONS`, `SQL_DATAGEN_DURATION` in minutes), logging the rows inserted every 30 seconds.

## Kerberos setup details

> [!NOTE]
> The Kerberos example is skipped on CFK (`exit 111`): SQL Server finds the Active Directory domain through the DNS of
> the Samba domain controller (`dns:` and fixed IP addresses in the compose override), which Kubernetes pods do not get.

`debezium-sqlserver-source-kerberos.sh` authenticates with Windows integrated authentication instead of a
SQL login. The `database.*` keys that are not Debezium options are passed to the Microsoft JDBC driver, the
same way `database.encrypt` already is:

```json
"database.hostname": "sqlserver.kdemo.local",
"database.user": "KDEMO\\connectuser",
"database.encrypt": "false",
"database.integratedSecurity": "true",
"database.authenticationScheme": "JavaKerberos"
```

There is no `database.password`. `database.hostname` must be the host name of the service principal
`MSSQLSvc/sqlserver.kdemo.local`, not an alias or an IP address.

It reuses the whole Kerberos stack of `connect/connect-jdbc-sqlserver-source` — the Samba Active Directory
domain controller, the SSSD-enabled SQL Server image, the keytabs and the `SQLJDBCDriver` JAAS entry. See
[Kerberos setup details](../connect-jdbc-sqlserver-source/README.md#kerberos-setup-details) there, including
the rule that **the first label of the realm must be the NetBIOS domain name** (`KDEMO.LOCAL` / `KDEMO`).

On top of that, CDC needs:

- `EXEC sys.sp_cdc_enable_db` and `sys.sp_cdc_enable_table` on `dbo.customers`, run by `sa`;
- SQL Server Agent, enabled with `sqlagent.enabled = true` in `kerberos/mssql.conf`;
- `db_owner` for the Windows login, so Debezium can read the `cdc` schema and the change tables.

The example checks the snapshot records, then a row inserted afterwards and captured through CDC, then that
the connector sessions are Kerberos:

```text
auth_scheme   login_name
KERBEROS      KDEMO\connectuser
```

> [!NOTE]
> The Microsoft JDBC driver authenticates with Kerberos through `Subject.getSubject()`, which throws
> `UnsupportedOperationException` from Java 23 on ([JEP 486](https://openjdk.org/jeps/486)), and the
> Connect image of CP 8.3 and later ships Java 25. The example therefore switches the worker to an Azul
> JDK 21 with `playground container change-jdk --container connect --version 21`. The first Kerberos
> connection then takes about 100 seconds on a cold container, so the topic assertions allow 240 seconds.

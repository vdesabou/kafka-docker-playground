# JDBC SQL Server source connector

## Objective

Quickly test the [JDBC Source](https://docs.confluent.io/kafka-connectors/jdbc/current/source-connector/overview.html) connector with Microsoft SQL Server 2019, using either the jTDS or the Microsoft JDBC driver.

## Prerequisites

* With CP 8.x, the JDBC connector version must be 10.8.0 or later (the scripts exit with code 111 otherwise).
* `sqlserver-jtds-ssl.sh` exits with code 111 on CP 5.9.0 and older (non `ubi8` images), see [#1107](https://github.com/vdesabou/kafka-docker-playground/issues/1107).

## How to run

```bash
playground run -f sqlserver-microsoft.sh
```

| Script | Description |
| --- | --- |
| `sqlserver-jtds.sh` | jTDS driver, no SSL |
| `sqlserver-jtds-ssl.sh` | jTDS driver, SSL encryption (`ssl=require`) |
| `sqlserver-microsoft.sh` | Microsoft driver, no SSL (`encrypt=false`) |
| `sqlserver-microsoft-ssl.sh` | Microsoft driver, SSL encryption with server certificate validation against a truststore |
| `sqlserver-microsoft-kerberos.sh` | Microsoft driver, Windows integrated authentication with Kerberos (`authenticationScheme=JavaKerberos`), against a Samba Active Directory domain |

With `--enable-sql-datagen`, `playground run` injects rows in the `dbo.customers` table for 10 minutes once the example succeeded (see [Benchmark](#benchmark)):

```bash
playground run -f sqlserver-microsoft.sh --enable-sql-datagen

# inject rows for 2 minutes only
SQL_DATAGEN_DURATION=2 playground run -f sqlserver-microsoft.sh --enable-sql-datagen
```

## What the script does

1. SSL variants only: creates a self-signed certificate for `CN=sqlserver` and a JKS truststore (see below).
2. Starts the environment with a `sqlserver` container (`mcr.microsoft.com/mssql/server:2019-latest`).
3. Creates database `testDB` and table `customers` (identity `id` starting at 1001) with 4 rows.
4. Creates the source connector (`sqlserver-source` or `sqlserver-source-ssl`) in `incrementing` mode on `id`, with `topic.prefix=sqlserver-`.
5. Inserts one more row, then verifies that 5 records land in topic `sqlserver-customers` with `playground topic consume`.

## Benchmark

[`benchmark-load.bash`](benchmark-load.bash) loads rows in the `dbo.customers` table of the example for [`playground connector benchmark`](https://kafka-docker-playground.io/#/playground%20connector%20benchmark). Once the example is running:

```bash
# time to capture 1M rows inserted in one transaction
playground connector benchmark --nb-records 1000000 --shape bulk

# 100k transactions of one row
playground connector benchmark --nb-records 100000 --shape small-txn
```

The connector is paused while the rows are loaded, then resumed, and the benchmark measures the time it takes to produce the records. The connector uses `"mode": "incrementing"`, which only captures new rows, so `--shape update` is refused.

`playground run -f sqlserver-microsoft.sh --enable-sql-datagen` uses the same load once the example succeeded: one row per transaction (`--shape small-txn`) from 5 parallel sessions for 10 minutes (`SQL_DATAGEN_SESSIONS`, `SQL_DATAGEN_DURATION` in minutes), logging the rows inserted every 30 seconds.

## Kerberos setup details

> [!NOTE]
> The Kerberos example is skipped on CFK (`exit 111`): SQL Server finds the Active Directory domain through the DNS of
> the Samba domain controller (`dns:` and fixed IP addresses in the compose override), which Kubernetes pods do not get.

`sqlserver-microsoft-kerberos.sh` connects with Windows integrated authentication instead of a SQL login:

```json
"connection.url": "jdbc:sqlserver://sqlserver.kdemo.local:1433;databaseName=testDB;encrypt=false;authenticationScheme=JavaKerberos;integratedSecurity=true;"
```

There is no `connection.user` and no `connection.password`: the connector authenticates as the Active
Directory account `connectuser`.

A plain MIT KDC is not enough here. SQL Server on Linux resolves the Kerberos principal of a login through
Active Directory, with the account given by `privilegedadaccount`, so the example runs a **Samba Active
Directory domain controller** (`kerberos/samba-ad-dc/`), which provides the KDC, the LDAP directory and the
DNS zone of the `KDEMO.LOCAL` realm. On first start it provisions the domain, creates the `sqluser`
service account with the `MSSQLSvc/sqlserver.kdemo.local:1433` SPNs and the `connectuser` client
account, and exports both keytabs to a volume shared with the other containers.

The three pieces that make it work, each in `kerberos/`:

| File | Mounted in | Why |
| --- | --- | --- |
| `mssql.conf` | `sqlserver:/var/opt/mssql/mssql.conf` | `privilegedadaccount = sqluser` and `kerberoskeytabfile`, which is how SQL Server reads the keytab and queries Active Directory |
| `mssql-krb5.conf` | `sqlserver:/etc/krb5.conf` | the realm and its KDC, plus `default_keytab_name` |
| `connect-jaas.conf` | `connect:/etc/kafka/sqljdbc-jaas.conf` | the `SQLJDBCDriver` JAAS entry the Microsoft JDBC driver looks up, pointed at `connectuser.keytab` |

The worker JVM is told where that JAAS file is with `-Djava.security.auth.login.config`, **appended** to the
existing `KAFKA_OPTS` of the `connect` container. Overwriting `KAFKA_OPTS` instead of appending to it is the
usual way this breaks.

The script asserts the authentication really was Kerberos, not NTLM, with:

```sql
SELECT c.auth_scheme, s.login_name
FROM sys.dm_exec_connections c
JOIN sys.dm_exec_sessions s ON s.session_id = c.session_id
WHERE s.login_name = 'KDEMO\connectuser';
```

```text
auth_scheme   login_name
KERBEROS      KDEMO\connectuser
```

> [!IMPORTANT]
> **The first label of the realm must be the NetBIOS domain name.** The realm here is `KDEMO.LOCAL` and the
> NetBIOS name is `KDEMO`. A longer name with a hyphen, such as the realm `KERBEROS-DEMO.LOCAL` with the
> NetBIOS name `KERBEROSDEMO` (a NetBIOS name cannot contain a hyphen), makes SQL Server consider the
> account to be in a domain it does not belong to, and `CREATE LOGIN [DOMAIN\user] FROM WINDOWS` fails with:
>
> ```text
> Msg 15401, Level 16, State 1
> Windows NT user or group 'KERBEROSDEMO\connectuser' not found. Check the name again.
> ```
>
> while a Kerberos connection fails with *"The login is from an untrusted domain and cannot be used with
> Integrated authentication"*. SQL Server rejects the name without querying SSSD, LDAP or DNS, and logs
> nothing, so neither a packet capture nor `sssd` debug logs show anything: `getent passwd 'DOMAIN\user'`
> answers correctly all along. Everything else can look right and the login still cannot be created.

> [!NOTE]
> The Microsoft JDBC driver authenticates with Kerberos through `Subject.getSubject()`, which throws
> `UnsupportedOperationException` from Java 23 on ([JEP 486](https://openjdk.org/jeps/486)), and the
> Connect image of CP 8.3 and later ships Java 25. The connector then fails validation with
> `Could not connect to database. getSubject is not supported`, whatever the Kerberos setup. The example
> therefore switches the worker to an Azul JDK 21 when it detects Java 23 or later:
>
> ```bash
> playground container change-jdk --container connect --version 21
> ```

The containers use the fixed subnet `10.177.0.0/24` (the domain controller needs a known IP, as it is the
DNS server of the SQL Server container). Change it in
`docker-compose.plaintext.microsoft-kerberos.yml` if it collides with another network on your machine.

## SSL setup details

Create a self-signed certificate and import it into a truststore:

```bash
openssl req -x509 -nodes -newkey rsa:2048 -subj '/CN=sqlserver' -keyout /tmp/mssql.key -out /tmp/mssql.pem -days 365
keytool -importcert -alias MSSQLCACert -noprompt -file /tmp/mssql.pem -keystore /tmp/truststore.jks -storepass confluent
```

`ssl/mssql.conf` forces encryption on the server:

```ini
[network]
tlscert = /tmp/mssql.pem
tlskey = /tmp/mssql.key
tlsprotocols = 1.2
forceencryption = 1
```

It is mounted in the `sqlserver` container with the certificate and key:

```yaml
    volumes:
      - ../../connect/connect-jdbc-sqlserver-source/ssl/mssql.conf:/var/opt/mssql/mssql.conf
      - ../../connect/connect-jdbc-sqlserver-source/ssl/mssql.pem:/tmp/mssql.pem
      - ../../connect/connect-jdbc-sqlserver-source/ssl/mssql.key:/tmp/mssql.key
```

jTDS: the truststore is set at JVM level on the `connect` container (`docker-compose.plaintext.jtds-ssl.yml`, which also mounts `ssl/truststore.jks` at `/tmp/truststore.jks`):

```yaml
      KAFKA_OPTS: -Djavax.net.ssl.trustStore=/tmp/truststore.jks -Djavax.net.ssl.trustStorePassword=confluent
```

```json
"connection.url": "jdbc:jtds:sqlserver://sqlserver:1433/testDB;ssl=require"
```

Microsoft driver: the truststore is set in the [connection URL](https://docs.microsoft.com/en-us/sql/connect/jdbc/connecting-with-ssl-encryption?view=sql-server-ver16):

```json
"connection.url": "jdbc:sqlserver://sqlserver:1433;databaseName=testDB;encrypt=true;trustServerCertificate=false;trustStore=/tmp/truststore.jks;trustStorePassword=confluent;"
```

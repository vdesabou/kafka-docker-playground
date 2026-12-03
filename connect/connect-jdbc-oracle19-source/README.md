# JDBC Oracle 19c Source connector

## Objective

Quickly test the [JDBC Source](https://docs.confluent.io/kafka-connectors/jdbc/current/source-connector/overview.html) connector with Oracle 19c.

## Prerequisites

* With CP 8.x, the JDBC connector version must be 10.8.0 or later (the scripts exit with code 111 otherwise).
* Oracle Database image: the scripts first try to download a prebuilt image from the playground ECR repository or its S3 bucket (Confluent employees only, needs AWS credentials: see this [Slack thread](https://confluent.slack.com/archives/C0116NM415F/p1636391410032900) and [this one](https://confluent.slack.com/archives/C0116NM415F/p1636389483030900)). Otherwise, download Oracle Database 19c (19.3) for Linux x86-64 `LINUX.X64_193000_db_home.zip` (or `LINUX.ARM64_1919000_db_home.zip` on Apple silicon) from this [page](https://www.oracle.com/database/technologies/oracle19c-linux-downloads.html) and place it in this folder. The first run then builds the image `oracle/database:19.3.0-ee` with the [oracle/docker-images](https://github.com/oracle/docker-images/blob/master/OracleDatabase/SingleInstance/README.md) project, which takes about 10 minutes.

**Make sure to increase the Docker disk image size (96 GB is known to work)**:

![Docker image disk](Screenshot1.png)

## How to run

```bash
playground run -f oracle19.sh
```

| Script | Description |
| --- | --- |
| `oracle19.sh` | No SSL (`jdbc:oracle:thin:@oracle:1521/ORCLCDB`) |
| `oracle19-ssl.sh` | SSL encryption (TCPS on port 1532), server DN verified |
| `oracle19-mtls.sh` | SSL encryption + mutual TLS (case #3 in this [document](https://www.oracle.com/technetwork/topics/wp-oracle-jdbc-thin-ssl-130128.pdf)) |
| `oracle19-mtls-db-auth.sh` | SSL encryption + mutual TLS + DB authentication with the client certificate (case #4 in the same document) |
| `oracle19-kerberos.sh` | Kerberos authentication against an MIT KDC, no database password ([details](#kerberos-setup-details)). Switches the Connect worker to JDK 21 when it runs Java 23 or later |

The [Oracle JDBC thin driver SSL white paper](https://www.oracle.com/technetwork/topics/wp-oracle-jdbc-thin-ssl-130128.pdf) is the best resource for Oracle DB and SSL.

### Performance testing

With `--enable-sql-datagen`, `playground run` injects rows in the `CUSTOMERS` table for 10 minutes once the example succeeded (see [Benchmark](#benchmark)):

```bash
playground run -f oracle19.sh --enable-sql-datagen

# inject rows for 2 minutes only
SQL_DATAGEN_DURATION=2 playground run -f oracle19.sh --enable-sql-datagen
```

Increase `SQL_DATAGEN_SESSIONS` (default `5`) to increase throughput.

## What the script does

1. Gets or builds the Oracle Database image and starts it (alone first for the SSL variants), then waits for `DATABASE IS READY TO USE`.
2. Creates user `C##MYUSER` with the `CONNECT`, `CREATE SESSION`, `CREATE TABLE`, `CREATE SEQUENCE` and `CREATE TRIGGER` privileges.
3. SSL variants only: creates the Oracle wallets and the JKS stores, copies the `.ora` files from `ssl/` or `mtls/` into the container and restarts the listener (see below).
4. Creates table `CUSTOMERS` (identity `ID`, trigger `TRG_CUSTOMERS_UPD` setting `UPDATE_TS` on insert/update) and inserts 5 rows.
5. Creates the source connector (`oracle-source`, `oracle-source-ssl`, `oracle-source-mtls` or `oracle-source-mtls-db-auth`) in `timestamp` mode on `UPDATE_TS`, with `numeric.mapping=best_fit`, `schema.pattern=C##MYUSER`, `table.whitelist=CUSTOMERS` and `topic.prefix=oracle-`.
6. Verifies that records land in topic `oracle-CUSTOMERS` with `playground topic consume`.

## Benchmark

[`benchmark-load.bash`](benchmark-load.bash) loads rows in the `CUSTOMERS` table for [`playground connector benchmark`](https://kafka-docker-playground.io/#/playground%20connector%20benchmark), with the same database user and container database (CDB or PDB) as the variant of the example that was run. Once the example is running:

```bash
# time to capture 1M rows inserted in one transaction
playground connector benchmark --nb-records 1000000 --shape bulk

# 100k transactions of one row, then 1M updates of existing rows
playground connector benchmark --nb-records 100000 --shape small-txn
playground connector benchmark --nb-records 1000000 --shape update
```

The connector is paused while the rows are loaded, then resumed, and the benchmark measures the time it takes to produce the records.

`playground run -f oracle19.sh --enable-sql-datagen` uses the same load once the example succeeded: one row per transaction (`--shape small-txn`) from 5 parallel sessions for 10 minutes (`SQL_DATAGEN_SESSIONS`, `SQL_DATAGEN_DURATION` in minutes), logging the rows inserted every 30 seconds.

## SSL setup details

### SSL encryption

The `oracle` container is started first to generate the certificates in Oracle wallets. Wallet `/tmp/server` is created with:

```bash
# Create a wallet for the test CA
orapki wallet create -wallet /tmp/root -pwd WalletPasswd123
# Add a self-signed certificate to the wallet
orapki wallet add -wallet /tmp/root -dn CN=root_test,C=US -keysize 2048 -self_signed -validity 3650 -pwd WalletPasswd123
# Export the certificate
orapki wallet export -wallet /tmp/root -dn CN=root_test,C=US -cert /tmp/root/b64certificate.txt -pwd WalletPasswd123

# Create a wallet for the Oracle server, with auto login enabled
orapki wallet create -wallet /tmp/server -pwd WalletPasswd123 -auto_login
# Add a user in the wallet (a new pair of private/public keys is created)
orapki wallet add -wallet /tmp/server -dn CN=server,C=US -pwd WalletPasswd123 -keysize 2048
# Export the certificate request to a file
orapki wallet export -wallet /tmp/server -dn CN=server,C=US -pwd WalletPasswd123 -request /tmp/server/creq.txt
# Using the test CA, sign the certificate request
orapki cert create -wallet /tmp/root -request /tmp/server/creq.txt -cert /tmp/server/cert.txt -validity 3650 -pwd WalletPasswd123
# Add the test CA's trusted certificate to the wallet
orapki wallet add -wallet /tmp/server -trusted_cert -cert /tmp/root/b64certificate.txt -pwd WalletPasswd123
# Add the user certificate to the wallet
orapki wallet add -wallet /tmp/server -user_cert -cert /tmp/server/cert.txt -pwd WalletPasswd123
```

`truststore.jks` is created by importing the test CA certificate:

```bash
keytool -import -v -alias testroot -file /tmp/b64certificate.txt -keystore /tmp/truststore.jks -storetype JKS -storepass 'welcome123' -noprompt
```

The Oracle listener is reconfigured with a TCPS endpoint, using `ssl/listener.ora`:

```text
SSL_CLIENT_AUTHENTICATION = FALSE

WALLET_LOCATION =
  (SOURCE =
    (METHOD = FILE)
    (METHOD_DATA =
      (DIRECTORY = /tmp/server)
    )
  )

LISTENER =
(DESCRIPTION_LIST =
  (DESCRIPTION =
    (ADDRESS = (PROTOCOL = IPC)(KEY = EXTPROC1))
    (ADDRESS = (PROTOCOL = TCP)(HOST = 0.0.0.0)(PORT = 1521))
  )
  (DESCRIPTION =
     (ADDRESS = (PROTOCOL = TCPS)(HOST = 0.0.0.0)(PORT = 1532))
   )
)

DEDICATED_THROUGH_BROKER_LISTENER=ON
DIAG_ADR_ENABLED = off
```

`ssl/sqlnet.ora`:

```text
NAME.DIRECTORY_PATH= (TNSNAMES, EZCONNECT, HOSTNAME)
WALLET_LOCATION =
   (SOURCE =
     (METHOD = FILE)
     (METHOD_DATA =
       (DIRECTORY = /tmp/server)
     )
   )

SSL_CLIENT_AUTHENTICATION = FALSE
SSL_CIPHER_SUITES = (SSL_ECDHE_RSA_WITH_AES_256_GCM_SHA384, SSL_DHE_RSA_WITH_AES_256_GCM_SHA384, SSL_ECDHE_RSA_WITH_AES_128_GCM_SHA256, SSL_DHE_RSA_WITH_AES_128_GCM_SHA256, SSL_RSA_WITH_AES_256_GCM_SHA384, SSL_RSA_WITH_AES_128_GCM_SHA256)
```

`ssl/tnsnames.ora`:

```text
ORCLPDB1=
  (DESCRIPTION =
    (ADDRESS = (PROTOCOL = TCPS)(HOST = 0.0.0.0)(PORT = 1532))
    (CONNECT_DATA =
      (SERVER = DEDICATED)
      (SERVICE_NAME = ORCLPDB1)
    )
  )
```

The connector uses the TCPS URL, the truststore, and forces the driver to verify that the server DN matches:

```json
"connection.oracle.net.ssl_server_dn_match": "true",
"connection.url": "jdbc:oracle:thin:@(DESCRIPTION=(ADDRESS=(PROTOCOL=TCPS)(HOST=oracle)(PORT=1532))(CONNECT_DATA=(SERVICE_NAME=ORCLCDB))(SECURITY=(SSL_SERVER_CERT_DN=\"CN=server,C=US\")))",
"connection.javax.net.ssl.trustStore": "/tmp/truststore.jks",
"connection.javax.net.ssl.trustStorePassword": "welcome123"
```

With JDBC connector versions lower than 10.x, `connection.*` driver properties are not supported and must be set at JVM level instead.

### SSL encryption + mutual TLS

`truststore.jks` is the same as above. A client `keystore.jks` is created and its certificate signed by the test CA:

```bash
keytool -genkey -alias testclient -dname 'CN=connect,C=US' -storepass 'welcome123' -storetype JKS -keystore /tmp/keystore.jks -keyalg RSA
# Generate a CSR (Certificate Signing Request)
keytool -certreq -alias testclient -file /tmp/csr.txt -keystore /tmp/keystore.jks -storepass 'welcome123'
# Sign the client certificate using the test CA (inside the oracle container)
orapki cert create -wallet /tmp/root -request /tmp/csr.txt -cert /tmp/cert.txt -validity 3650 -pwd WalletPasswd123
# Import the test CA certificate, then the signed certificate
keytool -import -v -noprompt -alias testroot -file /tmp/b64certificate.txt -keystore /tmp/keystore.jks -storepass 'welcome123'
keytool -import -v -alias testclient -file /tmp/cert.txt -keystore /tmp/keystore.jks -storepass 'welcome123'
```

The `.ora` files in `mtls/` are the same as above except `SSL_CLIENT_AUTHENTICATION = TRUE` (and `SQLNET.AUTHENTICATION_SERVICES = (TCPS,NTS,BEQ)` in `sqlnet.ora`, used by the DB authentication variant).

The connector additionally sets:

```json
"connection.javax.net.ssl.keyStore": "/tmp/keystore.jks",
"connection.javax.net.ssl.keyStorePassword": "welcome123"
```

### SSL encryption + mutual TLS + DB authentication

User `C##MYUSER` is altered to be identified by the client certificate:

```sql
ALTER USER C##MYUSER IDENTIFIED EXTERNALLY AS 'CN=connect,C=US';
```

The connector does not set `connection.user` / `connection.password`, and sets `"connection.oracle.net.authentication_services": "(TCPS)"`.

## Kerberos setup details

> [!NOTE]
> Not supported with `--environment cfk` (the example exits 111): the database accepts only Kerberos tickets for
> `oracle/<its own hostname>`. With docker the container hostname is `oracle.kerberos-demo.local`; a Kubernetes pod
> hostname cannot have dots, so the pod is `oracle` while the clients ask for `oracle/oracle.kerberos-demo.local`, and the
> database closes the connection (`IO Error: Got minus one from a read call`).

`oracle19-kerberos.sh` authenticates the connector with Kerberos instead of a database password:

```json
"connection.url": "jdbc:oracle:thin:@oracle.kerberos-demo.local:1521/ORCLPDB1",
"connection.oracle.net.authentication_services": "(KERBEROS5)",
"connection.oracle.net.kerberos5_cc_name": "/shared/connectuser.ccache",
"connection.oracle.net.kerberos5_mutual_authentication": "true"
```

There is no `connection.user` and no `connection.password`. These are the properties documented in
[JDBC Connector Drivers](https://docs.confluent.io/kafka-connectors/jdbc/current/jdbc-drivers.html#kerberos-authentication),
passed to the Oracle thin driver by the `connection.` prefix.

Unlike SQL Server, Oracle needs **no Active Directory**: it matches the authenticated Kerberos principal
against the name of an externally identified database user, so a plain MIT KDC is enough
(`kerberos/kdc-server/`, the same image as `connect/connect-sftp-source`, also used by the PostgreSQL Kerberos examples with `SERVICE_NAME=postgres`). The KDC creates two principals
and exports their keytabs to a volume shared with the other containers:

| Principal | Used by |
| --- | --- |
| `oracle/oracle.kerberos-demo.local@EXAMPLE.COM` | the database, through `SQLNET.KERBEROS5_KEYTAB` |
| `connectuser@EXAMPLE.COM` | the connector, through its ticket cache |

The database side is turned on by appending to `sqlnet.ora`:

```text
SQLNET.AUTHENTICATION_SERVICES=(BEQ,KERBEROS5)
SQLNET.KERBEROS5_CONF=/shared/krb5.conf
SQLNET.KERBEROS5_CONF_MIT=TRUE
SQLNET.KERBEROS5_KEYTAB=/shared/oracle.keytab
SQLNET.AUTHENTICATION_KERBEROS5_SERVICE=oracle
```

and the user is created with no password at all:

```sql
ALTER SESSION SET CONTAINER=ORCLPDB1;
CREATE USER "CONNECTUSER@EXAMPLE.COM" IDENTIFIED EXTERNALLY;
```

It is created in the **ORCLPDB1** pluggable database, not in the CDB root like the other scripts of this
folder: a common user name has to start with `C##`, which a Kerberos principal does not.

The connector reads a ticket cache rather than a keytab, so the example creates one with
`kinit -k -t /shared/connectuser.keytab -c /shared/connectuser.ccache`, which is what
`connection.oracle.net.kerberos5_cc_name` points at.

> [!IMPORTANT]
> **The example switches the Connect worker to JDK 21 when it runs on Java 23 or later**, which is the
> case from Confluent Platform 8.3 (its images ship Java 25). The Oracle thin driver authenticates through `Subject.getSubject()`,
> which throws `UnsupportedOperationException` from Java 23 on ([JEP 486](https://openjdk.org/jeps/486) then removed the security manager entirely in Java 24), and the connector fails with
> `Could not connect to database. getSubject is not supported` whatever the Kerberos configuration.
> `-Djava.security.manager=allow` works around it on Java 23 only, not from Java 24, so the example
> installs an Azul JDK 21 in the worker and restarts it:
>
> ```bash
> playground container change-jdk --container connect --version 21
> ```
>
> It used to `exit 111` (skipped) instead, which meant it never ran in CI on the default CP version.

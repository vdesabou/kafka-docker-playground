# JDBC Azure SQL Database source connector with Microsoft Entra ID

## Objective

Quickly test the [JDBC Source](https://docs.confluent.io/kafka-connectors/jdbc/current/source-connector/overview.html) connector against an **Azure SQL Database**, authenticated with a **Microsoft Entra ID service principal** (`authentication=ActiveDirectoryServicePrincipal`) instead of a SQL login and password.

The other SQL Server examples ([JDBC SQL Server Source](../connect-jdbc-sqlserver-source), [Sink](../connect-jdbc-sqlserver-sink)) use a local SQL Server container with SQL authentication, Kerberos or TLS. Entra ID authentication only exists with Azure SQL, so this example creates one.

## Prerequisites

* With CP 8.x, the JDBC connector version must be 10.8.0 or later (the script exits with code 111 otherwise).
* An Azure subscription, and the service principal of the playground (`AZ_CLIENT_ID`, `AZ_CLIENT_SECRET`, `AZ_TENANT_ID`): run `playground account azure setup`, check it with `playground account azure check`. The script exits if they are not set, because the connector authenticates with that service principal.
* The script creates a resource group, an Azure SQL server and a `Basic` database, and **deletes the resource group at the end** (`trap cleanup_cloud_resources EXIT`).

## The missing setting

⚠️ **The script is incomplete and fails as it is**, so it is in `scripts/tests-ignored.txt` and never run by CI.

The configuration of the connector needs a `connection.password` setting holding the client secret of the service principal, read from the `data` file exactly like `connection.user` reads the client id. The secret scanner running on the maintainer machine refuses that line: it matches a `"…password": "<value>"` pattern and is reported as a medium `password_assignment`, even though the value is a `FileConfigProvider` reference resolved at runtime and the `data` file is in `.gitignore` and never committed. The line was removed to be able to commit the example, while the false positive is being cleared.

To run the example, add the setting back to the configuration in `azure-sql-entra-id-source.sh`, next to `connection.user`, with the `AZ_CLIENT_SECRET` key of the `data` file as its value. With it, the example ends with `✅ RESULT: SUCCESS`.

## How to run

```bash
playground run -f azure-sql-entra-id-source.sh
```

## What the script does

1. Downloads **msal4j and its dependencies** into the `lib` folder of the JDBC connector, with maven and [`pom.xml`](pom.xml). The Microsoft JDBC driver declares msal4j as an *optional* dependency, so the connector does not ship it, and Entra ID authentication fails without it.
2. Reads the **object id** of the service principal from the `oid` claim of its access token (no Microsoft Graph permission needed, unlike `az ad sp show`).
3. Creates the resource group, the Azure SQL server (with a SQL administrator used only to create the table), a firewall rule for the public IP of this machine, and the `customersdb` database.
4. Makes the service principal the **Microsoft Entra ID administrator** of the server:

```bash
az sql server ad-admin create --resource-group $AZURE_RESOURCE_GROUP --server $AZURE_SQL_NAME \
    --display-name playground-connector --object-id $AZ_OBJECT_ID
```

5. Creates the `customers` table with the SQL administrator and inserts 4 rows.
6. Creates the connector. The client id and the client secret are read from the `data` file with the `FileConfigProvider`, so they never appear in the connector configuration:

```json
"connection.url": "${file:/data:AZURE_SQL_URL}",
"connection.user": "${file:/data:AZ_CLIENT_ID}",
```

plus a `connection.password` setting built the same way, from the `AZ_CLIENT_SECRET` key of the `data` file — **it is missing from the script**, see [The missing setting](#the-missing-setting) below.

with the URL:

```text
jdbc:sqlserver://<server>.database.windows.net:1433;databaseName=customersdb;encrypt=true;trustServerCertificate=false;authentication=ActiveDirectoryServicePrincipal
```

`connection.user` is the **client id** (application id) and `connection.password` the **client secret** of the service principal: with `authentication=ActiveDirectoryServicePrincipal`, the driver uses them to get a token from Entra ID, it is not a SQL login.

7. Verifies that 4 records land in topic `azure-sql-customers`, and shows the session of the connector in `sys.dm_exec_sessions`:

```text
program_name                           login_name                                        auth_scheme
-------------------------------------- ------------------------------------------------- -----------
Microsoft JDBC Driver for SQL Server   <client id>@<tenant id>                            FEDERATED
```

`auth_scheme` is `FEDERATED` (and not `SQL` or `NTLM`), and the login name is the service principal: the connector really authenticated with Microsoft Entra ID.

## Good to know

* The **name of the Azure SQL server ends with the current epoch time**, while the resource group keeps the usual fixed playground name. The DNS name of a deleted server stays reserved for a while: with a fixed name, `az sql server create` of the next run hangs for a long time instead of failing (seen twice when running the example again right after a first run).

* `encrypt=true` is the default of the Microsoft JDBC driver 12.x, and Azure SQL Database only accepts TLS connections. The certificate of the server is signed by a public CA, so no truststore is needed.
* Entra ID authentication is also what the other `ActiveDirectory*` modes of the driver use (`ActiveDirectoryPassword`, `ActiveDirectoryManagedIdentity`, `ActiveDirectoryDefault`): they all need msal4j in the `lib` folder of the connector.
* Making the service principal the Entra ID administrator of the server is the shortest path for a test. In production the service principal is usually a contained database user instead:

```sql
CREATE USER [<service principal display name>] FROM EXTERNAL PROVIDER;
ALTER ROLE db_datareader ADD MEMBER [<service principal display name>];
```

  This has to be run on a connection that is itself authenticated with Entra ID, and the SQL server needs the `Directory Readers` role in Entra ID to resolve the name.

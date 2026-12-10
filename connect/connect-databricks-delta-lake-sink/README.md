# Databricks Delta Lake Sink connector

## Objective

Quickly test the [Databricks Delta Lake Sink](https://docs.confluent.io/kafka-connectors/databricks-delta-lake-sink/current/overview.html) connector.

## Prerequisites

> `playground account databricks setup` validates and stores the workspace (token, the HTTP path and host of the SQL warehouse you pick, the S3 staging bucket and its keys) and prints the grants to give, see [Databricks examples: set up a workspace](https://kafka-docker-playground.io/#/databricks). `playground account databricks check` verifies it.

### Databricks setup

Follow all the steps from [Set up Databricks Delta Lake (AWS)](https://docs.confluent.io/kafka-connectors/databricks-delta-lake-sink/current/databricks-aws-setup.html#set-up-databricks-delta-lake-aws).

The script downloads the Simba Spark JDBC driver (`SparkJDBC42.jar`) if it is not present, copies it into the connector `lib` folder, and makes sure the Databricks SQL warehouse is running before starting the environment (when the http path is a SQL warehouse). The AWS CLI is used to empty the staging bucket.

With CP 8.x, the minimal supported connector version is 1.0.0 (the script exits with code 111 otherwise).

| Variable | Description |
| --- | --- |
| `DATABRICKS_AWS_BUCKET_NAME` | Staging Amazon S3 bucket name |
| `DATABRICKS_AWS_BUCKET_REGION` | Region of the staging bucket |
| `DATABRICKS_AWS_STAGING_S3_ACCESS_KEY_ID` | AWS access key ID with access to the staging bucket (optional, see below) |
| `DATABRICKS_AWS_STAGING_S3_SECRET_ACCESS_KEY` | AWS secret access key with access to the staging bucket (optional, see below) |
| `DATABRICKS_SERVER_HOSTNAME` | Databricks server hostname |
| `DATABRICKS_HTTP_PATH` | HTTP path of a Databricks SQL warehouse (`/sql/1.0/warehouses/...`) or all-purpose cluster (`sql/protocolv1/o/...`) |
| `DATABRICKS_TOKEN` | Databricks personal access token |

Without the two staging keys (an AWS account that no longer allows long-lived IAM access keys), the connector writes to the bucket with your own AWS credentials, short-lived ones (SSO) included: the script takes them like the AWS examples (`handle_aws_credentials`), mounts them in the connect container as `~/.aws/credentials`, and sends empty `staging.s3.access.key.id` / `staging.s3.secret.access.key`, so the S3 writer embedded in the connector uses the default AWS credentials chain. Your identity needs `s3:ListBucket`, `s3:GetBucketLocation`, `s3:GetObject`, `s3:PutObject` and `s3:DeleteObject` on the bucket; `COPY INTO` still reads it through the external location of the workspace.

## How to run

```bash
playground run -f databricks-delta-lake-sink.sh
```

| Script | Description |
| --- | --- |
| `databricks-delta-lake-sink.sh` | Sink Avro `pageviews` records to a Delta Lake table, staged in Amazon S3 |

## What the script does

1. Downloads the Simba Spark JDBC driver if needed and ensures the Databricks SQL warehouse is running (skipped when the http path is an all-purpose cluster). Stops with the Databricks error if the warehouse start is refused (for example `denyReason: INACTIVE` when the workspace is deactivated).
2. Empties the staging S3 bucket.
3. Produces 100 Avro records to topic `pageviews_<user>_<run>_<cp version>_<environment>` (datagen `pageviews` schema) with `playground topic produce`. `<user>` is `$USER` and `<run>` is `$GITHUB_RUN_NUMBER` (the epoch when not set), `<environment>` is `$PLAYGROUND_ENVIRONMENT` (CI runs this example in its `plaintext` and `cfk` jobs at the same time), in lower case, other characters than letters and digits replaced by `_`. One topic per run because the connector skips, and never auto-creates the table for, records whose offset is not above a file left under `topics/<topic>/` in the staging bucket by an earlier run (the bucket is not always emptied, for example when the caller is not allowed to).
4. Creates the `databricks-delta-lake-sink` connector, mapping the topic to a table of the same name, created by the connector (`delta.lake.table.auto.create=true`). The table name includes the user because the Databricks workspace is shared: writing into a table created by someone else fails with `[INSUFFICIENT_PERMISSIONS] Insufficient privileges: Principal '...' does not have SELECT on Table 'workspace.default.pageviews'`. The table is new on each run, so it only holds the records of this run.
5. Waits for the consumer lag to reach zero with `playground connector show-lag`.
6. Checks that the 100 records are in the table with `SELECT COUNT(*)` (`databricks_wait_for_table_rows`: SQL Statement Execution API when the http path is a SQL warehouse, Command Execution API when it is an all-purpose cluster), and fails otherwise. The lag alone proves nothing: the staging S3 writer commits the offsets before the `COPY INTO`, so the lag reaches 0 even when the `COPY INTO` fails and the task is `FAILED`. When the `COPY INTO` fails, the connector log only shows `java.sql.SQLException (SQLState=HY000, vendorCode=500051)`: the real error is in the Query History of the SQL warehouse, for example `PERMISSION_DENIED: Principal '...' does not have READ FILES on External Location '...'` (the principal of the token needs `READ FILES` on the external location of the staging bucket).
7. Drops the table and removes the staged files of the topic (with the staging S3 keys, or your AWS credentials without them), as both are only for this run. A failure here only logs a warning.

You can verify that data is present in the table using the Databricks UI:

![Databricks UI](screenshot1.jpg)

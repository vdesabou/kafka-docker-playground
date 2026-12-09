# Fully Managed Oracle XStream CDC Source (Oracle 19c) Source connector

## Objective

Quickly test the [Fully Managed Oracle XStream CDC Source](https://docs.confluent.io/cloud/current/connectors/cc-oracle-xstream-cdc-source/cc-oracle-xstream-cdc-source-features.html) connector with Oracle 19c.

N.B: if you're a Confluent employee, please check this [link](https://confluent.slack.com/archives/C0116NM415F/p1636391410032900) and also [here](https://confluent.slack.com/archives/C0116NM415F/p1636389483030900).

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

| Variable | Description |
| --- | --- |
| `NGROK_AUTH_TOKEN` | Required. [Ngrok](https://ngrok.com) auth token, used to expose the Oracle port to the internet so that the fully managed connector can reach it ([sign up](https://dashboard.ngrok.com/signup), [get your token](https://dashboard.ngrok.com/get-started/your-authtoken)) |

**🚨WARNING🚨** Exposing a TCP port over internet with ngrok is a security risk on a personal machine. Prefer an AWS EC2 instance with [Confluent Static Egress IP Addresses](https://docs.confluent.io/cloud/current/networking/static-egress-ip-addresses.html#use-static-egress-ip-addresses-with-ccloud) allowed in its Security Group.

### Oracle image

Confluent employees get a prebuilt Oracle image from the playground ECR repository or its S3 bucket automatically (requires AWS credentials).
Otherwise, download Oracle Database 19c (19.3) for Linux x86-64 `LINUX.X64_193000_db_home.zip` from this [page](https://www.oracle.com/database/technologies/oracle19c-linux-downloads.html) and place it in `./LINUX.X64_193000_db_home.zip`.
The first time you run the script, it builds the docker image `oracle/database:19.3.0-ee` using this [project](https://github.com/oracle/docker-images/blob/master/OracleDatabase/SingleInstance/README.md). It takes about 10 minutes.

**Please make sure to increase Docker disk image size (96Gb is known to be working)**:

![Docker image disk](Screenshot1.png)

For `fully-managed-cdc-xstream-oracle19-ssl-wallet.sh`, the Oracle Instant Client 19.25 zip (`instantclient_19_25_arm64.zip` or `instantclient_19_25_x86.zip`) is downloaded automatically from [Oracle](https://www.oracle.com/database/technologies/instant-client/downloads.html) (direct link, no login needed, [Oracle Free Use Terms and Conditions](https://www.oracle.com/downloads/licenses/oracle-free-license.html)).

## How to run

```bash
export NGROK_AUTH_TOKEN=<your ngrok auth token>
playground run -f fully-managed-cdc-xstream-oracle19.sh
```

| Script | Description |
| --- | --- |
| `fully-managed-cdc-xstream-oracle19.sh` | Basic example: snapshot, then inserts, updates, deletes and a schema change |
| `fully-managed-cdc-xstream-oracle19-blocking-snapshot.sh` | Triggers an ad-hoc blocking snapshot through the signal table `CFLT_SIGNALS` (`signal.data.collection`) |
| `fully-managed-cdc-xstream-oracle19-ssl-wallet.sh` | Oracle listener over TLS (one-way), the connector uses the server `cwallet.sso` (`database.tls.mode`, `database.wallet.file`) |

With `--enable-sql-datagen` (`playground run -f fully-managed-cdc-xstream-oracle19.sh --enable-sql-datagen`), once the example succeeded, `playground run` injects rows in the `CUSTOMERS` table with [`benchmark-load.bash`](benchmark-load.bash) (the same load as `playground connector benchmark`) for 10 minutes: one row per transaction, from 5 parallel sessions, logging the rows inserted every 30 seconds. `SQL_DATAGEN_DURATION` (minutes, default `10`) and `SQL_DATAGEN_SESSIONS` (default `5`) change the duration and the number of sessions.

## What the script does

1. Gets or builds the Oracle 19c image, then starts Oracle and ngrok locally (the SSL variant first creates the Oracle wallets and TLS listener configuration from `ssl/`).
2. Enables XStream and supplemental logging (ARCHIVELOG mode is already on, set by the setup scripts of the Oracle image), creates the XStream administrator and the `c##cfltuser` connect user, and creates the XStream outbound server `XOUT`.
3. Runs the [`orclcdc_readiness.sql`](https://docs.confluent.io/cloud/current/connectors/cc-oracle-xstream-cdc-source/prereqs-validation.html#validate-prerequisites-completion) check (basic and blocking-snapshot variants).
4. Creates table `CUSTOMERS` with 5 initial rows.
5. Creates the fully managed `OracleXStreamSource` connector (Avro, `topic.prefix` `cflt`) pointing to the ngrok endpoint, then waits with `playground topic wait-for-records` until the 5 snapshot records are in the topic. `RUNNING` doesn't mean the snapshot is done: changes made before the snapshot starts end up in the snapshot instead of being streamed.
6. Runs DML (and a schema change) and verifies records in `cflt.C__CFLTUSER.CUSTOMERS` with `playground topic consume` (14 records; the blocking-snapshot variant checks 7, then 14 after the snapshot signal).
7. Deletes the connector at the end of the run.

## Troubleshooting

- `playground connector oracle-cdc-xstream generate-report` generates the Oracle XStream CDC connector diagnostics report.
- `playground connector oracle-cdc-xstream debug` runs various SQL commands to debug the XStream components.
- `playground analyze oracle-xstream-report -c oracle` generates the report and analyzes it (findings with exact values, root-cause patterns); `-f orclcdc_diag_<date>.html` analyzes an existing report.

## Benchmark

[`benchmark-load.bash`](benchmark-load.bash) is the same load as the self-managed example [`connect-cdc-xstream-oracle19-source`](../../connect/connect-cdc-xstream-oracle19-source/README.md#benchmark): it loads rows in the `CUSTOMERS` table for [`playground connector benchmark`](https://kafka-docker-playground.io/#/playground%20connector%20benchmark). Run the example, answer `n` when it asks to delete the connector, then:

```bash
# time to capture 100k rows inserted in one transaction
playground connector benchmark --nb-records 100000 --shape bulk

# 10k transactions of one row
playground connector benchmark --nb-records 10000 --shape small-txn
```

The connector runs in Confluent Cloud, so there is no JMX: the benchmark counts the records from the end offsets of the topics of the connector (`--topic` to choose them) and a drain starts measuring at the first records seen after the resume (Confluent Cloud takes a few seconds to restart the tasks), and the throughput includes the network between this machine and Confluent Cloud (ngrok tunnel). Compare runs made from the same machine.

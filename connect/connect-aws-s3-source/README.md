# S3 Source connector

## Objective

Quickly test the [S3 Source](https://docs.confluent.io/kafka-connectors/s3-source/current/index.html) connector, in both modes:

- [Backup and Restore Amazon S3 Source](https://docs.confluent.io/kafka-connectors/s3-source/current/backup-and-restore/overview.html): reads data written by the S3 sink connector.
- [Generalized Amazon S3 Source](https://docs.confluent.io/kafka-connectors/s3-source/current/generalized/overview.html) (`mode=GENERIC`, connector 2.0.0+): reads arbitrary files.

## Prerequisites

> `playground account aws setup` validates and stores the AWS keys and region (and with `--assume-role`, the IAM role of the assume-role variants), see [AWS examples: set up the credentials](https://kafka-docker-playground.io/#/aws). `playground account aws check` verifies them, service by service.

- An [AWS account](https://docs.aws.amazon.com/streams/latest/dev/before-you-begin.html#setting-up-sign-up-for-aws), see also [AWS Credentials](https://docs.confluent.io/kafka-connectors/s3-sink/current/overview.html#aws-credentials).
- AWS credentials: export `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_REGION`, or configure `~/.aws/credentials` and `~/.aws/config`.
- Version guards (the scripts exit with code `111` otherwise): connector 2.0.0+ requires CP 6.0+, and with CP 8.0+ connector version 2.6.16 or later is required when `--connector-tag` is set. `s3-source-generalized.sh` requires connector 2.0.0+, `s3-source-backup-and-restore-with-assuming-iam-role-config.sh` requires connector 2.5.1+.

Additional inputs for the IAM role variants:

| Variable / file | Used by | Description |
| --- | --- | --- |
| `$HOME/.aws/credentials-with-assuming-iam-role` | `s3-source-backup-and-restore-with-assuming-iam-role.sh` | AWS credentials file configured to assume the IAM role, mounted as `~/.aws/credentials` in the Connect container (with your `~/.aws/config`). Not needed with short-lived credentials (SSO, GitHub OIDC in CI): a profile assuming `AWS_STS_ROLE_ARN` is generated |
| `AWS_STS_ROLE_ARN` | `*-with-assuming-iam-role-config.sh`, `*-custom-aws-credential-provider.sh` | ARN of the IAM role to assume |
| `AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID` | `*-with-assuming-iam-role-config.sh`, `*-custom-aws-credential-provider.sh` | Access key of the account allowed to assume the role (not needed with short-lived credentials: the connector assumes the role from them, role chaining) |
| `AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_SECRET_ACCESS_KEY` | `*-with-assuming-iam-role-config.sh`, `*-custom-aws-credential-provider.sh` | Secret key of the account allowed to assume the role (not needed with short-lived credentials: the connector assumes the role from them, role chaining) |

## How to run

```bash
playground run -f s3-source-backup-and-restore.sh
```

| Script | Description |
| --- | --- |
| `s3-source-backup-and-restore.sh` | Backup and Restore mode with static credentials (`aws.access.key.id` / `aws.secret.access.key`) |
| `s3-source-backup-and-restore-proxy.sh` | Same, with the S3 sink and source connectors going through an nginx forward proxy (`s3.proxy.url=http://nginx-proxy:8888`) |
| `s3-source-backup-and-restore-with-assuming-iam-role.sh` | Default credentials provider chain, with an AWS credentials file that assumes an IAM role mounted in the Connect container (not supported with `cfk`) |
| `s3-source-backup-and-restore-with-assuming-iam-role-config.sh` | Built-in `io.confluent.connect.s3.auth.AwsAssumeRoleCredentialsProvider` configured with `s3.credentials.provider.sts.role.arn` (connector 2.5.1+) |
| `s3-source-backup-and-restore-assuming-iam-role-with-custom-aws-credential-provider.sh` | AssumeRole with a custom AWS credentials provider (`com.github.vdesabou.AwsAssumeRoleCredentialsProvider`, built from `awscredentialsprovider` or `awscredentialsprovider-v2` for connector 3.x). Since 2.5.1 the connector ships its own `AwsAssumeRoleCredentialsProvider`. ⚠️ The custom code is only an example and is not supported |
| `s3-source-generalized.sh` | Generalized mode reading `generalized.quickstart.json` |

## What the script does

Backup and Restore scripts:

1. Creates the bucket `pgbucket<user>` in `AWS_REGION` if required, and empties the per-run folder used as `topics.dir`.
2. Creates an S3 sink connector (`AvroFormat`, `flush.size=3`) and produces 10 Avro records to `s3-topic` with `playground topic produce`.
3. Downloads one of the Avro files and displays it with `playground tools read-avro-file`.
4. Creates the S3 source connector (`io.confluent.connect.s3.source.S3SourceConnector`) on the same `topics.dir`, with a `RegexRouter` transform adding the `copy_of_` prefix.
5. Verifies 9 records (3 complete files) are received in `copy_of_s3-topic` with `playground topic consume`.

Generalized script:

1. Creates the bucket if required and uploads `generalized.quickstart.json` to a `quickstart` folder.
2. Creates the S3 source connector with `mode=GENERIC`, `JsonFormat` and `topic.regex.list=quick-start-topic:.*`.
3. Verifies 9 records are received in `quick-start-topic` with `playground topic consume`.

Example of results for the generalized mode:

```json
{"f1":"value1"}
{"f1":"value2"}
{"f1":"value3"}
```

## Benchmark

[`benchmark-load.bash`](benchmark-load.bash) loads [`playground connector benchmark`](https://kafka-docker-playground.io/#/playground%20connector%20benchmark) with JSON files of `{"f1":"benchmark message <i>"}` lines (one record per line), uploaded to the `topics.dir` of the connector with the aws cli (same credentials as the example, region `s3.region`). It applies to the generalized mode only (`mode=GENERIC` with a JSON format, `s3-source-generalized.sh`); the Backup and Restore mode reads the files of a sink, and is refused. Once the example is running:

```bash
# drain of 100000 records in 10 files
playground connector benchmark --nb-records 100000

# per-object overhead: 2000 files of one record
playground connector benchmark --nb-records 2000 --shape small-txn

# throughput during 2 minutes while files of 20000 records are uploaded
playground connector benchmark --mode steady --duration 2m --nb-records 20000
```

The connector lists the objects after the last one it read (`startAfter`), so the files are named
`zz-benchmark-<epoch>-<batch>-<pid>-<n>.json`: they sort after the files of the example and of the previous runs.
For the same reason, steady mode uploads one file per batch, one after the other, and `--sessions` must not be used in
steady mode: an object uploaded after a higher name was read is skipped.

| Option | Load |
| --- | --- |
| `--shape bulk` (default) | files of `BENCHMARK_FILE_RECORDS` records (default `10000`) |
| `--shape small-txn` | one record per file: the cost of listing and opening each object (drain only, the upload of many small objects is slow) |
| `--mode steady` | one file of `--nb-records` records per batch |

`--shape update` and `--shape delete` are refused: a rewritten object is not read again.

In generalized mode, a task gets `task.batch.size` files at a time (default `10`), and the connector looks for new files
every `s3.poll.interval.ms` (default `60000`), reconfiguring its task. With the default load (files of 10000 records),
the drain therefore goes by steps of 100000 records per minute, whatever the speed of the connector: raise
`task.batch.size` or lower `s3.poll.interval.ms` to see the difference. The task restarts reset its JMX counters, so
the benchmark counts the records in the topic instead, and says so.

A steady load faster than that (the summary says the load generated much more than the connector processed) leaves
files in the bucket, that the next runs read too: rerun the example, which empties the `topics.dir` folder.

# Fully Managed AWS Lambda Sink connector

## Objective

Quickly test the [Fully Managed AWS Lambda Sink](https://docs.confluent.io/cloud/current/connectors/cc-aws-lambda-sink.html) connector.

## Prerequisites

> `playground account aws setup` validates and stores the AWS keys and region (and with `--assume-role`, the IAM role of the assume-role variants), see [AWS examples: set up the credentials](https://kafka-docker-playground.io/#/aws). `playground account aws check` verifies them, service by service.

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

* Make sure you have an [AWS account](https://docs.aws.amazon.com/streams/latest/dev/before-you-begin.html#setting-up-sign-up-for-aws).
* Set up [AWS Credentials](https://docs.confluent.io/kafka-connectors/s3-sink/current/overview.html#aws-credentials).

AWS credentials: export `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and `AWS_REGION`, or configure `~/.aws/credentials` and `~/.aws/config`. The AWS user must be allowed to create IAM roles and Lambda functions. The Confluent Cloud cluster is expected on AWS in `AWS_REGION`. With static keys the connector gets them in its config; with an SSO session (short-lived credentials), or when `AWS_PROVIDER_INTEGRATION_ID` is set, it authenticates with a Confluent Cloud provider integration (`IAM Roles`), created once per environment, see [Fully managed examples: provider integration](https://kafka-docker-playground.io/#/aws?id=🤝-fully-managed-examples-provider-integration).

## How to run

```bash
playground run -f fully-managed-lambda-sink.sh
```

| Script | Description |
| --- | --- |
| `fully-managed-lambda-sink.sh` | AWS Lambda Sink connector invoking a Python function synchronously |

## What the script does

1. Recreates IAM role `pg<USER>fmlambdabrole<TAG_BASE>` (with the `AWSLambdaBasicExecutionRole` policy) and Lambda function `pg<USER>fmlambdafn<TAG_BASE>` from `my-add-function/add.py` (runtime `python3.12`). The function creation is retried (up to 10 times, 10 seconds apart) while Lambda cannot assume the new role yet (`The role defined for the function cannot be assumed by Lambda`: IAM is eventually consistent).
2. Bootstraps the Confluent Cloud environment and recreates topic `add-topic`.
3. Produces 10 Avro records with `playground topic produce`.
4. Creates the fully managed connector `LambdaSink_<USER>` (`single` configuration mode, `sync` invocation) and waits for it to be running.
5. Verifies that the `success-<connector id>` topic contains 10 records, and displays the `error-<connector id>` topic, with `playground topic consume`.
6. Asks for confirmation before deleting the connector, then (on exit) before deleting the role and the function.

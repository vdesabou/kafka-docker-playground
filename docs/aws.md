# ☁️ AWS examples: set up the credentials

The AWS examples run against a **real AWS account**:

- self-managed: `connect/connect-aws-*` (S3, Kinesis, SQS, DynamoDB, Lambda, CloudWatch Logs and Metrics, Redshift)
  and `connect/connect-jdbc-aws-*` (Redshift, Athena);
- fully managed: `ccloud/fm-aws-*`.

Every example creates its own resources (bucket `pgbucket<user>`, stream, queue, table, function…) and deletes them.
What they need is **access keys** allowed to do it and a **region**; the assume-role variants also need an **IAM
role** to assume (and, with access keys, the keys of a second account that assumes it).

`playground account aws setup` validates and stores the keys and the region, and optionally creates that IAM role.
`playground account aws check` tells you, in a few seconds, whether everything still works, service by service.

?> **TL;DR**: create an access key for your IAM user, `aws configure` (or pass `--profile`), run
`playground account aws setup --region <region>`, run an example.

## 📋 What you need

| What | Why | How |
| --- | --- | --- |
| The **access key of an IAM user**, or an **SSO session** (Granted `assume`, `aws sso login`) | the examples and the connectors use it; with an SSO session the fully managed connectors authenticate with a Confluent Cloud provider integration (see [Fully managed examples](/aws?id=🤝-fully-managed-examples-provider-integration)) | IAM → Users → your user → Security credentials → Create access key, or your SSO portal |
| Permissions on the services you run | each example creates and deletes its resources | see [Which example needs what](/aws?id=🗺️-which-example-needs-what) |
| A **region** | the examples create their resources there; the fully managed ones also their Confluent Cloud cluster | one Confluent Cloud supports (e.g. `eu-west-3`, `us-east-1`) |
| The `aws` CLI, or Docker | `setup` and `check` run it (else the `amazon/aws-cli` image the examples use) | optional |

## 🚀 Step by step

### 1. Run `playground account aws setup`

```bash
playground account aws setup --region eu-west-3                 # keys of the environment, else ~/.aws/credentials
playground account aws setup --profile my-sandbox --region eu-west-3
```

```text
🔑 keys AKIA6PUJ… from first profile [default] of ~/.aws/credentials, region eu-west-3
✅ keys work: arn:aws:iam::123456789012:user/you (account 123456789012)
💾 stored AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY and AWS_REGION
🩺 what these credentials can do:
…
🎉 the AWS credentials are ready for the AWS examples
```

Temporary credentials (an SSO session token) are validated but not stored, as they expire: only `AWS_REGION` is. The
examples read the session from the environment or `~/.aws/credentials` at each run, and the fully managed connectors
use a provider integration instead (below).

### 2. The assume-role variants (optional)

The `*assuming-iam-role*` scripts of the S3, DynamoDB, Kinesis, SQS, Lambda, CloudWatch and Redshift examples have
the connector assume an IAM role with the keys of a **second account** and the external id `123`. `--assume-role`
creates that role in the account of your keys:

```bash
playground account aws setup --assume-role --assume-role-profile my-second-account --dry-run   # print the policies
playground account aws setup --assume-role --assume-role-profile my-second-account
```

| Created | What for |
| --- | --- |
| Role `kdp-assume-role-<user>`, trust policy: the principal of the second account, condition `sts:ExternalId = 123` | what the connector assumes (`AWS_STS_ROLE_ARN`) |
| Inline policy `pg-examples`: S3 on `pgbucket*`, Kinesis, SQS, DynamoDB, Lambda invoke, CloudWatch Logs and Metrics, Redshift describe | what the variants do with the role |
| Stored `AWS_STS_ROLE_ARN`, `AWS_ACCOUNT_WITH_ASSUME_ROLE_AWS_ACCESS_KEY_ID` / `_SECRET_ACCESS_KEY` | read by the variants |

When the second account is another AWS account, its user also needs a policy allowing `sts:AssumeRole` on the role:
`setup` says so.

The `*-with-assuming-iam-role.sh` scripts (without `-config` in their name) don't read these variables: the connector
assumes the role through its AWS SDK profile. They mount `$HOME/.aws/credentials-with-assuming-iam-role` as the
`~/.aws/credentials` of connect, a file in this format:

```ini
[default]
role_arn = arn:aws:iam::123456789012:role/kdp-assume-role-you
source_profile = second-account
role_session_name = kafka-docker-playground

[second-account]
aws_access_key_id = AKIA…
aws_secret_access_key = …
```

The `aws` commands these scripts run on the host (creating the bucket, the stream…) keep using `AWS_ACCESS_KEY_ID`.

#### With short-lived credentials (SSO): no second account

With an SSO session (or GitHub OIDC in CI), the connector assumes `AWS_STS_ROLE_ARN` **from your own session** (IAM role
chaining, 1 hour per assumed session, renewed by the connector). Neither the second account keys nor
`$HOME/.aws/credentials-with-assuming-iam-role` are needed: `handle_aws_assume_role_credentials` leaves the key fields
of the config empty (the provider then uses the default credentials chain, which reads the session from the credentials
file mounted in connect), and generates the profile file of the `*-with-assuming-iam-role.sh` scripts:

```text
🎭 the connector assumes arn:aws:iam::123456789012:role/my-role from the short-lived credentials (role chaining): no key in its config, its STS client uses the default credentials chain
🎭 connect gets /tmp/aws_credentials_assume_role: profile assuming arn:aws:iam::123456789012:role/my-role from the short-lived credentials (role chaining)
```

The role must trust your session's role, with the external id:

```json
{
  "Effect": "Allow",
  "Principal": { "AWS": "arn:aws:iam::123456789012:root" },
  "Action": "sts:AssumeRole",
  "Condition": {
    "StringEquals": { "sts:ExternalId": "123" },
    "ArnLike": { "aws:PrincipalArn": "arn:aws:iam::123456789012:role/aws-reserved/sso.amazonaws.com/*/AWSReservedSSO_<permission set>_*" }
  }
}
```

`playground account aws setup --assume-role` creates it for you when your credentials are short-lived: role
`kdp-assume-role-<user>`, trusted by the role of your current session (`aws:PrincipalArn`) with that external id, the
same permission policy, and only `AWS_STS_ROLE_ARN` stored (an SSO session is never stored, it expires; `--dry-run`
prints the policies). With an existing role, store its ARN instead:
`playground secrets set AWS_STS_ROLE_ARN --value <role arn> --plain`. `playground account aws check` then assumes it
from your session:

```text
✅ Assume role arn:aws:iam::123456789012:role/kdp-assume-role-you from your session (role chaining) with external id 123 (like the assume-role variants with short-lived credentials)
``` When the second account keys
are stored, the config variants keep using them, and an existing `$HOME/.aws/credentials-with-assuming-iam-role` wins
for the profile variants.

### 3. Check, then run an example

```bash
playground account aws check
playground run -f connect/connect-aws-s3-sink/s3-sink.sh
```

## 🤝 Fully managed examples: provider integration

A fully managed connector config has no session token field, so the `ccloud/fm-aws-*` examples (S3 sink and source,
DynamoDB sink and CDC source, Lambda sink, Kinesis source, SQS source, CloudWatch Logs source) pick their
authentication with `ccloud_aws_connector_auth`, right after `bootstrap_ccloud_environment`:

| Your credentials | The connector config |
| --- | --- |
| static access key, `AWS_PROVIDER_INTEGRATION_ID` not set | `aws.access.key.id` and its secret, as before |
| SSO session (short-lived), or `AWS_PROVIDER_INTEGRATION_ID` set | `"authentication.method": "IAM Roles"`, `"provider.integration.id": "<id>"`: no AWS key |

Without `AWS_PROVIDER_INTEGRATION_ID` (environment or `playground secrets`), the example finds or creates, once per
Confluent Cloud environment:

| Resource | What |
| --- | --- |
| IAM role `kdp-ccloud-pi-<user>` | inline policy `kdp-ccloud-provider-integration`: the `pg*` resources of the examples only (`cloud-resources cleanup` keeps it) |
| Provider integration `kdp-aws-<user>` | in the current Confluent Cloud environment (`confluent provider-integration create --cloud aws --customer-role-arn …`) |
| Trust policy | the Confluent Cloud role of the provider integration: `sts:AssumeRole` with its external id, and `sts:TagSession` (without it, the connector fails its validation with `Connection pool shut down`). The environment of the last run: switching environments rewrites it |

```text
🛠️ creating the IAM role kdp-ccloud-pi-you, assumed by the Confluent Cloud provider integration (access to the pg* resources of the examples only)
🤝 creating the Confluent Cloud provider integration kdp-aws-you in environment env-xxxxxx, for the IAM role kdp-ccloud-pi-you
🔐 allowing arn:aws:iam::<confluent account>:role/cspi-xxxxx (provider integration cspi-xxxxx) to assume kdp-ccloud-pi-you
⏳ arn:aws:iam::<confluent account>:role/cspi-xxxxx is not usable in a trust policy yet, retrying for up to 2 minutes
⏳ waiting 15 seconds for IAM to propagate the trust policy
🤝 provider integration cspi-xxxxx of environment env-xxxxxx → arn:aws:iam::123456789012:role/kdp-ccloud-pi-you
🤝 the connector authenticates with the Confluent Cloud provider integration cspi-xxxxx (IAM Roles, no AWS key in its config)
```

The next runs find both and skip straight to the last line. Your session needs `iam:CreateRole`, `iam:PutRolePolicy`
and `iam:UpdateAssumeRolePolicy` the first time; otherwise ask for a provider integration and set
`AWS_PROVIDER_INTEGRATION_ID` (it belongs to one Confluent Cloud environment). A provider integration only works with a
cluster on AWS. The CloudWatch Metrics sink has no provider integration option, and the Redshift sink still uses static keys.

## 🩺 When something stops working: `playground account aws check`

`check` takes the keys exactly where the examples do (environment or secrets store, then the first profile of
`~/.aws/credentials`, session token included), then checks the region, each service, the bucket name of your examples, and the assume-role
setup:

```text
🔑 keys AKIA6PUJ… from AWS_ACCESS_KEY_ID / AWS_SECRET_ACCESS_KEY (secrets store)
✅ keys work: arn:aws:iam::123456789012:user/you (account 123456789012)
✅ Region eu-west-3
✅ S3
✅ Kinesis
✅ SQS
✅ DynamoDB
✅ Lambda
✅ IAM roles
✅ CloudWatch Logs
✅ CloudWatch Metrics
✅ Redshift
✅ Athena
✅ Bucket pgbucketyou exists in eu-west-3
✅ Assume role arn:aws:iam::123456789012:role/kdp-assume-role-you with the second account keys and external id 123 (like the assume-role variants)

🎉 the AWS credentials are ready for the AWS examples
```

| `check` says | Likely cause |
| --- | --- |
| `InvalidClientTokenId` | the access key id is unknown or deleted (or a session token is missing for an `ASIA…` key) |
| `SignatureDoesNotMatch` | wrong secret access key, or a stray space / CR in it |
| `ExpiredToken` | temporary credentials expired |
| `<Service>: AccessDenied…` | the IAM user lacks a permission on that service: the line lists the examples it breaks |
| `EndpointConnectionError` | `AWS_REGION` is not a valid region |
| `temporary credentials (session token)` | fine for self-managed examples and `ccloud/fm-aws-*` (provider integration), refused for custom connectors |
| `Bucket pgbucket<user> belongs to another AWS account` | bucket names are global: run the S3 examples with another `USER` |
| `Bucket … exists in <region>, not in <AWS_REGION>` | the S3 examples expect it in `AWS_REGION`: delete it or change the region |
| `Assume role …: AccessDenied` | the trust policy of the role must name the principal of the second account keys, with `sts:ExternalId` `123` |

Exit code 1 means the keys don't work.

## 🗺️ Which example needs what

| Examples | Service permissions |
| --- | --- |
| `connect-aws-s3-sink` / `-source`, `fm-aws-s3-sink` / `-source`, filepulse S3 | S3 (create, list, put, get, delete the bucket `pgbucket<user>`) |
| `connect-aws-kinesis-source`, `fm-aws-kinesis-source` | Kinesis |
| `connect-aws-sqs-source`, `fm-aws-sqs-source` | SQS |
| `connect-aws-dynamodb-sink`, `fm-aws-dynamodb-sink`, `fm-aws-dynamodb-cdc-source` | DynamoDB |
| `connect-aws-lambda-sink`, `fm-aws-lambda-sink` | Lambda, and IAM (`CreateRole`, `AttachRolePolicy`, `PassRole`, `DeleteRole`: they create the role of their function) |
| `connect-aws-cloudwatch-logs-source`, `fm-aws-cloudwatch-logs-source` | CloudWatch Logs |
| `connect-aws-cloudwatch-metrics-sink`, `fm-aws-cloudwatch-metrics-sink` | CloudWatch (`PutMetricData`) |
| `connect-aws-redshift-sink`, `connect-jdbc-aws-redshift-*`, `fm-aws-redshift-sink` | Redshift and EC2 security groups (slow, and billed while running) |
| `connect-jdbc-aws-athena-source` | Athena, Glue, S3 |
| `fm-aws-s3-sink` provider integration script | `S3_PROVIDER_INTEGRATION_ID`, created by hand ([provider integration](https://docs.confluent.io/cloud/current/connectors/provider-integration/index.html)) |
| `ccloud/fm-aws-*` with an SSO session | IAM (`CreateRole`, `PutRolePolicy`, `UpdateAssumeRolePolicy` on `kdp-ccloud-pi-<user>`) the first time, see [Fully managed examples](/aws?id=🤝-fully-managed-examples-provider-integration) |
| `ccloud/fm-aws-*` | also a Confluent Cloud cluster on AWS: `playground account ccloud setup --cloud aws` |

## ⚙️ Options

| Flag | Use |
| --- | --- |
| `--profile <profile>` | take the keys (and the region) from a profile of your aws CLI |
| `--region <region>` | the region of the examples |
| `--assume-role` | also create the IAM role of the assume-role variants |
| `--assume-role-profile <profile>` | the keys of the second account; default the stored `AWS_ACCOUNT_WITH_ASSUME_ROLE_*` |
| `--dry-run` | print what would be stored and the IAM policies |
| `--no-store` | print the export commands instead of storing the values |

## 🤖 CI: GitHub OIDC, no access key

CI stores no AWS access key. Each job runs in the GitHub environment `cloud` (shared with the Azure login of CI) with
`permissions: id-token: write`, and `aws-actions/configure-aws-credentials` assumes the IAM role `vars.AWS_CI_ROLE_ARN`
with a GitHub OIDC token, for 6 hours. The role trusts exactly `repo:<owner>/<repo>:environment:cloud` (audience
`sts.amazonaws.com`).

What the role may do:

| Scope | Allowed |
| --- | --- |
| `kafka-docker-playground` bucket | read everything, write the CI results (`ci/`, `ci_output/`) |
| ECR `kafka-docker-playground/oracle-db-prebuilt` | pull and push the prebuilt Oracle image |
| S3 buckets, DynamoDB tables, SQS queues, Kinesis streams, Lambda functions, CloudWatch log groups, Redshift clusters named `pg*` | everything: the examples name their resources `pg<user>…` |
| CloudWatch metrics, EC2 | put / read metrics; describe, and create / delete the security groups of the Redshift examples |
| IAM roles named `pg*` | create / delete, attach only `AWSLambdaBasicExecutionRole`, pass them to Lambda only (the Lambda examples) |

A new AWS example must name its resources `pg…` (or the role needs one more statement).

The assume-role variants assume `vars.AWS_STS_ROLE_ARN` from that role (see "With short-lived credentials" in
step 2): a role with the same `pg*`
permissions, trusting the CI role with the external id `123`. `run-tests.sh` skips them when `AWS_STS_ROLE_ARN` is not
set.

The fully managed examples use the provider integration `vars.AWS_PROVIDER_INTEGRATION_ID` of the CI Confluent Cloud
environment, whose IAM role has the same `pg*` permissions (see [Fully managed examples](/aws?id=🤝-fully-managed-examples-provider-integration)).
Without that variable they are skipped (exit 111).

Some examples can't run with short-lived credentials, and are skipped in CI (exit 111 or `⏭ skipping`):

| Examples | Why |
| --- | --- |
| `fm-aws-cloudwatch-metrics-sink`, `fm-aws-redshift-sink`, custom connectors, other fully managed connectors with AWS keys | the connector config has no session token field: `⏭️ CI has AWS short live credentials (GitHub OIDC), a fully managed or custom connector needs an access key, skipping` |
| Snowflake Iceberg external volume (self-managed and fully managed) | they create an IAM role trusted by Snowflake with an inline policy, which the role may not do |

A fully managed example whose connector never gets the AWS keys (provider integration) sets
`AWS_KEYS_NOT_IN_CONNECTOR=true` before `handle_aws_credentials`: it then runs with short-lived credentials, in CI and
locally (SSO).

`CI_AWS_EXAMPLES_ENABLED` in ci.yml is a kill switch: when `false`, every example that calls `handle_aws_credentials`
exits 111 in CI, while `get_3rdparty_file` and the Oracle image download keep working.

It follows the repository variable `AWS_CI_ROLE_ARN`. With the variable empty, CI runs with no AWS login at all: the
"AWS credentials (GitHub OIDC)" step is skipped in every job, the AWS examples exit 111, an example that needs a file
from the S3 bucket (`get_3rdparty_file`) exits 111 too, and "Update README" / "Close the 🔥 issues" are skipped
(the CI results live in S3). The other tests run as usual, without result tracking. Setting the variable again
restores everything.

## 💡 Good to know

- **The examples read `~/.aws/credentials` naively**: only its first profile holding a key, whatever `AWS_PROFILE`
  says (its session token included, so an SSO session written there by Granted or `aws configure export-credentials`
  works). Storing the keys with `setup`, or exporting the session (`assume <profile>`), avoids the surprise.
- **Where the values are stored:** `playground secrets set` stores them in your secrets store (see
  [credentials](deep-dive-secrets.md)). When `secrets.github-repo` is configured (maintainers), it also pushes them to
  the GitHub Actions secrets and variables (CI itself logs in with GitHub OIDC, see above): use `--no-store` to try
  other keys without changing them.
- **Costs:** a run stopped halfway can leave a Redshift cluster, a Kinesis stream or a bucket behind:
  `playground cloud-resources aws list`, and `playground cloud-resources cleanup --resource aws --dry-run`.

## ☁️ The other accounts

[Accounts of the examples](/how-to-use?id=☁️-accounts-of-the-examples): the `setup` and `check` commands of every provider, and how they behave.

## 🧠 CLI reference

[playground account aws setup](/playground%20account%20aws%20setup) · [playground account aws check](/playground%20account%20aws%20check) ·
[playground secrets set](/playground%20secrets%20set)

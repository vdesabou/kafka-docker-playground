# Fully Managed HTTP Sink V2 connector

## Objective

Quickly test the [Fully Managed HTTP V2 Sink](https://docs.confluent.io/cloud/current/connectors/cc-http-sink-v2.html) connector.

A local HTTP server (from `connect/connect-http-sink`) is exposed to Confluent Cloud with Ngrok.

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

| Variable | Description |
| --- | --- |
| `NGROK_AUTH_TOKEN` | Ngrok auth token (can also be passed as first argument) |

### Exposing the local container over the internet

**🚨WARNING🚨** It is considered a security risk to run this example on your personal machine since you'll be exposing a TCP port over the internet using [Ngrok](https://ngrok.com). It is strongly encouraged to run it on an AWS EC2 instance where you'll use [Confluent Static Egress IP Addresses](https://docs.confluent.io/cloud/current/networking/static-egress-ip-addresses.html#use-static-egress-ip-addresses-with-ccloud) (only available for public endpoints on AWS) to allow traffic from your Confluent Cloud cluster to your EC2 instance using an EC2 Security Group.

An Ngrok auth token is necessary so that the fully managed connector can reach the local Docker container. Sign up at https://dashboard.ngrok.com/signup; your auth token is available on https://dashboard.ngrok.com/get-started/your-authtoken. The Ngrok web interface is available at http://localhost:4040.

## How to run

```bash
playground run -f fully-managed-http-v2-sink.sh
```

| Script | Description |
| --- | --- |
| `fully-managed-http-v2-sink.sh` | No authentication |
| `fully-managed-http-v2-basic-auth.sh` | Basic authentication (`auth.type` BASIC) |
| `fully-managed-http-v2-sink-oauth2.sh` | OAuth2 client credentials (`auth.type` OAUTH2) |
| `fully-managed-http-v2-sink-mtls-auth.sh` | HTTPS with mutual TLS (keystore and truststore from `connect/connect-http-sink/security`) |
| `fully-managed-http-v2-sink-csfle-cspe.sh` | Client-side encryption: CSFLE (field level) and CSPE (payload) decrypted by the connector with a KEK shared with Confluent in AWS KMS (see below) |

## What the script does

1. Bootstraps the Confluent Cloud environment and starts the HTTP server and Ngrok (`docker-compose.<variant>.yml`).
2. Recreates topic `http-topic` and produces 10 Avro records.
3. Creates the `HttpSinkV2` fully managed connector with one API (`apis.num` 1) pointing to the Ngrok URL.
4. Verifies that 10 records land in the `success-<connector id>` topic (`playground topic consume`). The mTLS variant also reads the messages back from the HTTP server.
5. Asks before deleting the connector.

## Client-side encryption: CSFLE and CSPE (`fully-managed-http-v2-sink-csfle-cspe.sh`)

[CSFLE and CSPE with fully managed connectors](https://docs.confluent.io/cloud/current/connectors/csfle.html). A fully managed connector can only decrypt with a key encryption key (KEK) **shared with Confluent**, in a cloud KMS. `local-kms` is a secret given to the client, and a fully managed connector has no setting for it: its only encryption settings are `csfle.enabled`, `sr.service.account.id` and `csfle.onFailure`. HashiCorp Vault is only supported when the KEK is not shared. The self-managed equivalent, without any cloud KMS, is in [connect/connect-http-sink](../../connect/connect-http-sink#client-side-encryption-csfle-and-cspe-http_csflesh-http_cspesh).

> [!WARNING]
> The example uses `HttpSinkV2`: the fully managed `HttpSink` (v1) is not in the [connectors that support CSFLE and CSPE](https://docs.confluent.io/cloud/current/connectors/csfle.html), even though it accepts the `csfle.*` settings. With them, it reads the KEK with the internal service account `_ConnectSR.SINK.<lsrc id>` instead of `sr.service.account.id`, and fails with `RestClientException: User is denied operation Read on Kek: <name>; error code: 40301`, then `Rule failed: encryptPII` (CSFLE) or `Malformed data. Length is negative` (CSPE).

Prerequisites, on top of the ones above:

* An environment with the **Stream Governance Advanced** package: export `ENVIRONMENT`, `CLUSTER_NAME`, `CLUSTER_CLOUD`, `CLUSTER_REGION`, `CLUSTER_CREDS` (and `SCHEMA_REGISTRY_CREDS`) for it. On another package the script exits with code 111.
* AWS credentials (`AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_REGION`) allowed to create and manage a KMS key.

What the script does:

1. 🔑 Looks up the AWS KMS key `alias/playground-csfle-$USER` in `AWS_REGION`, and creates it the first time only (about 1 USD a month): every run reuses it.
2. 🤝 Gets the key policy statement of the DEK Registry (`GET <schema registry url>/dek-registry/v1/policy`: role `arn:aws:iam::<confluent account>:role/confluent-schema-registry-kms-access`, `kms:Encrypt` and `kms:Decrypt`, scoped by `aws:PrincipalTag/TenantID` = the Schema Registry cluster id). If the key policy doesn't have it yet, adds it as `Confluent DEK Registry <lsrc id>`: one statement per Schema Registry cluster.
3. 🔐 Registers the shared KEK `playground-csfle-$USER` in the environment if missing: `confluent schema-registry kek create <name> --kms-type aws-kms --kms-key <arn> --shared`.
4. 👤 Creates (once) the service account `playground-csfle-$USER` given in `sr.service.account.id`, with `DeveloperRead` on the two subjects and on the KEK. A new role binding can take a few minutes to apply, so the script waits until the service account can read the KEK: `GET /dek-registry/v1/keks/<name>` with a Schema Registry API key of the service account, deleted at the end.
5. 📜 Registers two subjects, with the rule sets of the self-managed example and the shared KEK:
   * `csfle-payments-value`: field `creditCard` tagged `PII`, `ENCRYPT` rule.
   * `cspe-payments-value`: `ENCRYPT_PAYLOAD` rule.

   It then produces one record to each topic. The DEK Registry creates the data encryption keys, so the producer needs no KMS credentials.
6. Creates two `HttpSinkV2` connectors:

```json
"csfle.enabled": "true",
"sr.service.account.id": "<sa-xxxxx>",
"csfle.onFailure": "ERROR"
```

   * `HttpSinkV2_csfle_$USER` (the settings above, both topics) posts `creditCard` in clear to `/decrypted`, for the CSFLE and the CSPE record.
   * `HttpSinkV2_no_csfle_$USER` (no `csfle.enabled`, CSFLE topic only) posts `creditCard` still encrypted to `/encrypted`.

7. Checks the requests received by the HTTP server (`playground tools http-server requests`), then deletes the connectors, topics and subjects. The KMS key, the KEK and the service account stay for the next run.

With `csfle.onFailure` `ERROR`, a record that cannot be decrypted fails the connector and goes to the DLQ still encrypted. With `NONE`, it is written encrypted.

How to run:

```bash
playground run -f fully-managed-http-v2-sink-csfle-cspe.sh
```

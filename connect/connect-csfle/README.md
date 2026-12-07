# Client-side encryption (CSFLE and CSPE) with a self-managed connector

## Objective

Quickly test [CSFLE and CSPE with self-managed connectors](https://docs.confluent.io/platform/current/connect/manage-csfle.html), with Kafka and Schema Registry on Confluent Platform and the `local-kms` KMS type, so that it runs without cloud credentials. The connector is the [HTTP Sink](https://docs.confluent.io/kafka-connectors/http/current/overview.html), posting to the simple `httpserver` of [connect-http-sink](../connect-http-sink/README.md).

The fully managed equivalent (HTTP Sink V2, a KEK shared in AWS KMS) is [ccloud/fm-http-v2-sink](../../ccloud/fm-http-v2-sink/README.md), and the producer / consumer one is [schema-registry/data-contracts/csfle-local-kms.sh](../../schema-registry/data-contracts/csfle-local-kms.sh).

## Prerequisites

* CP 8.0 or later for CSFLE, 8.0.1 or later for CSPE, and HTTP Sink 1.7.10 or later.
* A Confluent Enterprise license with the CSFLE Add-On in `CSFLE_LICENSE` (`playground secrets set CSFLE_LICENSE`). Without it the scripts exit with code 111. `docker-compose.plaintext.csfle.yml` adds the DEK Registry to Schema Registry and passes the license as `confluent.license` and `confluent.license.addon.csfle`.
* `plaintext` environment only.

## How to run

```bash
playground run -f http_csfle.sh
```

| Script | Description |
| --- | --- |
| `http_csfle.sh` | Client-side field level encryption (CSFLE): the connector decrypts a `PII` field, or posts it encrypted without the KMS secret |
| `http_csfle_hcvault.sh` | Same CSFLE scenario against a real KMS: HashiCorp Vault (`transit` engine), the connector authenticates with a token |
| `http_cspe.sh` | Client-side payload encryption (CSPE): the connector decrypts the whole payload, a consumer without the secret cannot deserialize it |

## What the scripts do

* The schema is registered before the connector starts (no auto-registration with encryption rules):
  * CSFLE: field `creditCard` of `csfle/payment_pii.avsc` tagged `PII`, and the `ENCRYPT` domain rule of `csfle/payment_encrypt_ruleset.json`.
  * CSPE: `csfle/payment.avsc` without tags, and the `ENCRYPT_PAYLOAD` encoding rule of `csfle/payment_encrypt_payload_ruleset.json`.
* The producer encrypts with a random local secret (`LOCAL_SECRET`), and the connector gets the same secret to decrypt:

```json
"csfle.enabled": "true",
"value.converter": "io.confluent.connect.avro.AvroConverter",
"value.converter.schema.registry.url": "http://schema-registry:8081",
"value.converter.auto.register.schemas": "false",
"value.converter.use.latest.version": "true",
"value.converter.rule.executors._default_.param.secret": "<LOCAL_SECRET>"
```

With an external KMS, the `value.converter.rule.executors._default_.param.*` keys hold the KMS credentials instead (`access.key.id` / `secret.access.key` for AWS, and so on). The `key.converter.` or `value.converter.` prefix is required.

`http_csfle.sh` also creates `http-sink-no-kms-secret` without the secret. The rule cannot decrypt and, because of `"onFailure": "ERROR,NONE"` (`NONE` when reading), the record is posted with `creditCard` still encrypted. `http_cspe.sh` checks that a consumer without the secret cannot read the record: the payload is ciphertext, so the Avro deserializer fails (`SerializationException: Error deserializing Avro message ... java.io.EOFException`). With CSPE, `onFailure` `NONE` does not let a reader without the key get the record, unlike CSFLE where only the tagged fields stay encrypted.

⚠️ The KMS client is cached in the worker JVM, one per KEK url (Tink `KmsClients` registry, used by `KmsDriver.getKmsClient()` of the Schema Registry client). Once a connector holding the secret or the KMS credentials has decrypted a record, every other connector of the same worker decrypts records of that KEK too, even without credentials. That is why `http_csfle.sh` runs the connector without the secret first.

## A real KMS: HashiCorp Vault

`http_csfle_hcvault.sh` reuses the CSFLE setup against a HashiCorp Vault `transit` engine instead of the shared `local-kms` secret. The ruleset `csfle/payment_encrypt_ruleset_hcvault.json` points `encrypt.kms.key.id` at the Vault transit key:

```json
"params": {
  "encrypt.kek.name": "hcvault-kek1",
  "encrypt.kms.key.id": "http://vault:8200/transit/keys/csfle-kek",
  "encrypt.kms.type": "hcvault"
}
```

The resulting KEK URL is `hcvault://http://vault:8200/transit/keys/csfle-kek` (double scheme on purpose: `hcvault://` is the Tink KMS prefix, `http://...` is the Vault address). The connector authenticates with its own token:

```json
"value.converter.rule.executors._default_.param.token.id": "<VAULT_TOKEN>"
```

The worker itself has **no** `VAULT_TOKEN` / `VAULT_ADDR` env var: only a connector that sets `token.id` can decrypt. The script also runs a console consumer in a fresh JVM to show that, without the token, the ciphertext stays encrypted — a second connector without `token.id` would otherwise reuse the cached Vault client (see the ⚠️ note above) and silently succeed.

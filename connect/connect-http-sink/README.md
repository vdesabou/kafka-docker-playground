# HTTP Sink connector

## Objective

Quickly test the [HTTP Sink](https://docs.confluent.io/kafka-connectors/http/current/overview.html) connector.

The HTTP endpoint is [vdesabou/kafka-connect-http-demo](https://github.com/vdesabou/kafka-connect-http-demo) for the basic auth, SSL and mTLS variants, and a small Node.js server (`httpserver/`, or `httpserver-oauth2/` for OAuth2) for the no-auth and OAuth2 variants.

## Prerequisites

With CP 8.0+, connector version 1.7.10 or later is required (the scripts exit with code 111 otherwise).

## How to run

```bash
playground run -f http_no_auth.sh
```

| Script | Description |
| --- | --- |
| `http_no_auth.sh` | No authentication, JSON records posted to the simple `httpserver` |
| `http_basic_auth.sh` | Basic authentication (`auth.type=BASIC`) |
| `http_basic_auth-proxy.sh` | Basic authentication, through an nginx forward proxy (`http.proxy.host`/`http.proxy.port`) |
| `http_oauth2_auth.sh` | OAuth2 client credentials (`auth.type=OAUTH2`) against `httpserver-oauth2` |
| `http_ssl_basic_auth.sh` | HTTPS with truststore + basic authentication |
| `http_mtls_auth.sh` | HTTPS with mutual TLS (keystore + truststore, `auth.type=NONE`) |
| `http_csfle.sh` | Client-side field level encryption (CSFLE): the connector decrypts a `PII` field, or posts it encrypted without the KMS secret (see below) |
| `http_cspe.sh` | Client-side payload encryption (CSPE): the connector decrypts the whole payload (see below) |
| `http_plugin_versions.sh` | Two versions of the connector on one worker (KIP-891, CP 8.1+): `connector.plugin.version`, a version range, an upgrade with a config update (see below) |

## What the script does

1. With `--connector-tag` older than 1.7.14 only: downloads `jcl-over-slf4j-2.0.7.jar` and copies it into the HTTP connector `lib` folder, so that the `org.apache.http` logs show up (1.7.14+ ships it, CC-45231).
2. Starts the environment with the HTTP service matching the variant (and `nginx-proxy` for the proxy variant).
3. Produces 10 records to topic `http-messages` (strings, or JSON generated with faker for the no-auth and OAuth2 variants).
4. Sets `org.apache.http` log level to `TRACE` with `playground debug log-level set`.
5. Creates the HTTP Sink connector, with responses reported to `success-responses` / `error-responses`.
6. Verifies the result: either by calling the `/api/messages` endpoint of the demo service, or with `playground topic consume --topic success-responses --min-expected-messages 10`.

## Client-side encryption: CSFLE and CSPE (`http_csfle.sh`, `http_cspe.sh`)

[CSFLE and CSPE with self-managed connectors](https://docs.confluent.io/platform/current/connect/manage-csfle.html), with Kafka and Schema Registry on Confluent Platform and the `local-kms` KMS type, so that it runs without cloud credentials:

* CP 8.0 or later for CSFLE, 8.0.1 or later for CSPE, and a Confluent Enterprise license with the CSFLE Add-On in `CSFLE_LICENSE` (`playground secrets set CSFLE_LICENSE`). Without it the scripts exit with code 111. `docker-compose.plaintext.csfle.yml` adds the DEK Registry to Schema Registry and passes the license as `confluent.license` and `confluent.license.addon.csfle`.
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

## Several versions of the connector on one worker (`http_plugin_versions.sh`)

Since CP 8.1 (Apache Kafka 4.1, [KIP-891](https://cwiki.apache.org/confluence/display/KAFKA/KIP-891%3A+Running+multiple+versions+of+Connector+plugins)), a worker can load several versions of the same plugin, and each connector picks its version with `connector.plugin.version` (`key.converter.plugin.version`, `value.converter.plugin.version` and `header.converter.plugin.version` do the same for the converters). One connector can be upgraded, or rolled back, without touching the others and without restarting the worker. The script exits with code 111 on CP 8.0 and older, or with a `--connector-tag` that is not higher than 1.7.12.

1. Installs HTTP Sink 1.7.12 in `confluent-hub/confluentinc-kafka-connect-http/version-1.7.12` with `install_additional_connector_version`, next to the version of the example (latest, or `--connector-tag`). The plugin path entry is `/usr/share/confluent-hub-components/confluentinc-kafka-connect-http`, and each subfolder of a plugin path entry is a separate plugin location with its own class loader (`Loading plugin from: …/version-1.7.12` in the worker log). Two folders side by side under a `plugin.path` folder, the usual customer layout, work the same way.
2. `playground connector plugins` lists `io.confluent.connect.http.HttpSinkConnector` twice, `1.7.12` and `1.7.15`.
3. `http-sink-default` has no `connector.plugin.version`: it runs the latest version installed. `http-sink-pinned` has `"connector.plugin.version": "1.7.12"`. The status of a connector has the version of the connector and of each task (`"version":"1.7.12"`), shown by `playground connector status` as `🔢 plugin version: 1.7.12` (and `version` in `--json`).
4. A version that is not installed is refused by `playground connector validate` (and by a create or an update):

   ```text
   connector.plugin.version ->> Plugin io.confluent.connect.http.HttpSinkConnector not found that matches the version range [1.7.11,1.7.11], available versions: [1.7.12, 1.7.15]
   ```

5. A Maven version range, `[1.7.0,1.7.13)`, picks the highest installed version inside it (1.7.12).
6. `http-sink-pinned` is upgraded to the latest version with `playground connector set-plugin-version --connector http-sink-pinned --version 1.7.15` (with `--no-install`, it refuses 1.7.11, not installed): its tasks restart with the new version, `http-sink-default` is not touched, and the connector resumes from its committed offsets (15 responses for 15 records).

Layout of the versions on the worker (KIP-891, "Best Practices for Operators": each version of a plugin in its own
subfolder of a `plugin.path` entry, never two versions in one plugin folder):

| | `plugin.path` | Versions |
| --- | --- | --- |
| the playground | `/usr/share/confluent-hub-components/confluentinc-kafka-connect-http` (one entry per plugin of the example, the `CONNECT_PLUGIN_PATH` of its compose file) | `lib/` (the version of the example) and `version-1.7.12/`: two subfolders of the entry, so two plugin locations |
| a customer worker (usual layout) | `/usr/share/confluent-hub-components` | one folder per version at that level: `confluentinc-kafka-connect-http-1.7.12/`, `confluentinc-kafka-connect-http-1.7.15/` |

Don't copy the playground layout into a worker whose `plugin.path` is the parent folder: a `version-1.7.12/` folder
inside `confluentinc-kafka-connect-http/` is then part of the same plugin location as the other version (one class
loader with both versions: undefined behaviour).

Good to know:

- Any connector example can get other versions of its plugin the same way: `playground run -f http_no_auth.sh --connector-extra-version 1.7.12` (comma-separated, `owner/name:version` for another plugin of the example), then `playground connector set-plugin-version --connector http-sink --version 1.7.12` (`--version latest` to go back). `set-plugin-version` also installs a version that is not there yet, then restarts connect (`--no-install` refuses instead). `playground connector versions` lists them.
- Every worker of the cluster must have the version installed: a task assigned to a worker that does not have it fails.
- `playground connector status` warns when the connector and its tasks run different versions (`🔢 plugin version: connector 1.7.15, but task(s) 0:1.7.12`), which happens while a version change is in progress, or when workers have different plugins installed.
- A plugin must report its version: datagen before 0.7.4 returns `null` from `version()`, and the SMTs of `confluentinc/connect-transforms` report none (`available versions: [undefined, undefined]` for `transforms.<alias>.plugin.version`), so their versions cannot be told apart.

## Controlling the simple HTTP server

The `httpserver` used by `http_no_auth.sh` (port 9006) answers with a configurable status code, delay and body, and records the requests it receives, which is handy to reproduce error handling and retries. Drive it with `playground tools http-server`:

```bash
# return a given HTTP status code, add a delay (in ms) to each response
playground tools http-server set-response --status-code 503 --delay 2000

# set the JSON body returned
playground tools http-server set-response << 'EOF'
{"message":"Hello, World!"}
EOF

# close the connections without answering ("Connection reset", "Unexpected end of stream")
playground tools http-server set-response --close-connection

# what the connector sent (method, url, headers, body, status sent back), or wait for it
playground tools http-server requests --last 5 --headers
playground tools http-server requests --min-expected-requests 10 --grep '"product"'

# back to 200, no delay, {} (and forget the requests)
playground tools http-server reset
```

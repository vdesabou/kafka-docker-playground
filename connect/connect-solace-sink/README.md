# Solace Sink connector

## Objective

Quickly test the [Solace Sink](https://docs.confluent.io/kafka-connectors/solace/sink/current/overview.html) connector.

## Prerequisites

* With CP 8.x, connector version 2.1.16 or later.
* The Solace JMS client `sol-jms-10.19.0.jar` is downloaded from Maven Central on the first run and copied into the connector `lib` folder. Set `SOLACE_JMS_VERSION` to test another client version (connector versions that don't bundle commons-lang 2.6 need 10.13.0 or later).

## How to run

```bash
playground run -f solace-sink.sh
```

Solace UI is available at [127.0.0.1:8080](http://127.0.0.1:8080) (`admin`/`admin`).

## What the script does

1. Starts a Solace PubSub+ broker and waits for it to be ready.
2. Produces 10 string records to topic `sink-messages`.
3. Creates the Solace Sink connector writing to the queue `connector-quickstart` (`solace.dynamic.durables=true`) on `smf://solace:55555`.
4. Runs the Solace CLI script `show_queue_cmd` in the `solace` container and checks that the queue holds 10 messages.

The Solace CLI commands in `show_queue_cmd` are:

```
enable
show
queue connector-quickstart
```

## SMF over TLS

```bash
playground run -f solace-sink-ssl.sh
```

Same scenario as above, but the connector reaches the broker over TLS:

1. `playground tools cert create` creates in `security/` a CA (`snakeoil-ca-1.crt`), a server certificate for `solace` (SANs `solace`, `localhost`) and a keystore / truststore for `connect` (password `confluent`).
2. The broker takes one PEM file holding the server certificate and its private key: `tls_servercertificate_filepath: /run/secrets/solace-server.pem` (environment of the `solace` container, [`docker-compose.plaintext.ssl.yml`](docker-compose.plaintext.ssl.yml)) enables its TLS services, SMF over TLS on port 55443.
3. `openssl s_client -connect localhost:55443` checks the certificate presented by the broker:

```text
subject=C=US, ST=Ca, L=PaloAlto, O=CONFLUENT, OU=TEST, CN=solace
    Verify return code: 0 (ok)
```

4. The connector connects to `smfs://solace:55443` and validates the server certificate with the truststore:

```json
"solace.host": "smfs://solace:55443",
"solace.ssl.validate.certificate": "true",
"solace.ssl.truststore.path": "/tmp/truststore.jks",
"solace.ssl.truststore.password": "confluent",
"solace.ssl.keystore.path": "/tmp/keystore.jks",
"solace.ssl.keystore.password": "confluent",
```

> [!NOTE]
> The four `solace.ssl.keystore.*` / `solace.ssl.truststore.*` settings are all or nothing, even when the broker does not ask for a client certificate. With the truststore only, the connector validation fails with:
>
> ```text
> solace.ssl.keystore.path, solace.ssl.keystore.password, solace.ssl.truststore.path and solace.ssl.truststore.password are required to be configured for SSL connection.
> ```
>
> The example passes the keystore of `connect` (created by `playground tools cert create`) to satisfy it.

The connector is named `solace-sink-ssl`.

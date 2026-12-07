# PEM keystores instead of JKS

## Objective

Run a Kafka Connect worker whose Kafka clients read their private key and their certificates from **PEM** files ([`ssl.keystore.type=PEM`](https://kafka.apache.org/documentation/#security_ssl_key), Apache Kafka 2.7+ / CP 6.1+) against the brokers of the `2way-ssl` environment, which keep their JKS keystores. The two formats interoperate: only the way each side stores its key material changes.

PEM is what Kubernetes secrets, `cert-manager`, Vault and every librdkafka client (python, go, .net, C) hand out, so "we only have `tls.crt` and `tls.key`, must we build a JKS?" is a recurring question. The answer is no — with two rules that are easy to get wrong, both shown here.

## How to run

```bash
playground run -f pem-keystores.sh
```

`2way-ssl` environment (mutual TLS: the broker requires a client certificate).

## What the script does

1. Starts the `2way-ssl` environment with `docker-compose.2way-ssl.yml`, which switches every Kafka client of the Connect worker to PEM. The broker requires a client certificate, so the worker only reaches `RUNNING` if its PEM keystore was accepted.
2. Prints the properties the container really uses.
3. Produces 10 records and creates a `FileStreamSinkConnector`, so that the producer and the consumer of the worker — not only its admin client — are proven to authenticate with the PEM keystore.
4. Converts a JKS keystore to PEM files with `playground tools cert convert --to pem`, checks them with `playground tools cert inspect`, and shows the inline form with `--to properties`.

## The worker configuration

```yaml
CONNECT_SSL_KEYSTORE_TYPE: PEM
CONNECT_SSL_KEYSTORE_LOCATION: /tmp/kafka.connect.keystore.pem
CONNECT_SSL_KEYSTORE_PASSWORD:
CONNECT_SSL_TRUSTSTORE_TYPE: PEM
CONNECT_SSL_TRUSTSTORE_LOCATION: /etc/kafka/secrets/snakeoil-ca-1.crt
CONNECT_SSL_TRUSTSTORE_PASSWORD:
```

repeated for `CONNECT_PRODUCER_`, `CONNECT_CONSUMER_`, `CONNECT_CONFLUENT_TOPIC_` and the two `CONFLUENT_MONITORING_INTERCEPTOR_` prefixes, because each of those is a separate Kafka client:

```text
consumer.ssl.keystore.location=/tmp/kafka.connect.keystore.pem
consumer.ssl.keystore.type=PEM
consumer.ssl.truststore.location=/etc/kafka/secrets/snakeoil-ca-1.crt
consumer.ssl.truststore.type=PEM
producer.ssl.keystore.location=/tmp/kafka.connect.keystore.pem
producer.ssl.keystore.type=PEM
producer.ssl.truststore.location=/etc/kafka/secrets/snakeoil-ca-1.crt
producer.ssl.truststore.type=PEM
ssl.keystore.location=/tmp/kafka.connect.keystore.pem
ssl.keystore.type=PEM
ssl.truststore.location=/etc/kafka/secrets/snakeoil-ca-1.crt
ssl.truststore.type=PEM
```

## Good to know

* **A PEM keystore is one file**, holding the private key *and* the certificate chain. `playground tools cert create` writes them separately (`connect.key` and `connect.certificate.pem`, next to the JKS ones), so the example concatenates them before the worker starts:

```yaml
command:
  - bash
  - -c
  - cat /etc/kafka/secrets/connect.key /etc/kafka/secrets/connect.certificate.pem > /tmp/kafka.connect.keystore.pem && exec /etc/confluent/docker/run
```

  The alternative is to pass the two of them inline, as `ssl.keystore.key` and `ssl.keystore.certificate.chain`, with no file at all. The truststore is simply the CA bundle (`snakeoil-ca-1.crt`), or `ssl.truststore.certificates` inline.

* **No keystore password, ever.** With PEM, only `ssl.key.password` is allowed, and only when the private key is an encrypted PKCS#8 one. A keystore password — an empty one included — is refused at startup:

```text
org.apache.kafka.common.config.ConfigException: Invalid value org.apache.kafka.common.config.ConfigException:
SSL key store password cannot be specified with PEM format, only key password may be specified
```

  Setting the variable to `""` in a docker compose override does **not** help: the value is still a password. The variable has to be *removed*, which is what a key with no value does in an override file:

```yaml
CONNECT_SSL_KEYSTORE_PASSWORD:
```

  The same applies to the truststore: `SSL trust store password cannot be specified for PEM format`.

* **Only Kafka clients understand PEM.** `CONNECT_VALUE_CONVERTER_SCHEMA_REGISTRY_SSL_*` configures the REST client of Schema Registry, not a Kafka client: it has no `PEM` type and keeps a JKS or PKCS12 keystore. Same for the Connect REST listener (`listeners.https.ssl.*`, Jetty) and for Control Center.

* **The private key must be PKCS#8** (`-----BEGIN PRIVATE KEY-----`, or `-----BEGIN ENCRYPTED PRIVATE KEY-----` with `ssl.key.password`). The default SSL engine factory does not read the PKCS#1 form (`-----BEGIN RSA PRIVATE KEY-----`): convert it with `openssl pkcs8 -topk8`.

## From a JKS keystore to PEM

```bash
playground tools cert convert --file kafka.client.keystore.jks --to pem --password confluent
```

```text
✅ kafka.client.keystore-client.certificate.pem
   certificate chain of 'client' (2 certificate(s), the first one is its own): librdkafka ssl.certificate.location
✅ kafka.client.keystore-client.key.pem
   private key of 'client' (PKCS#8, not encrypted: keep it private): librdkafka ssl.key.location
✅ kafka.client.keystore.truststore.pem
   1 trusted certificate(s) (CA bundle): librdkafka ssl.ca.location
```

and the same thing inline, for a client that has nowhere to write files:

```bash
playground tools cert convert --file kafka.client.keystore.jks --to properties --password confluent
```

```text
ssl.keystore.type=PEM
ssl.keystore.certificate.chain=-----BEGIN CERTIFICATE-----\n\
ssl.keystore.key=-----BEGIN ENCRYPTED PRIVATE KEY-----\n\
ssl.truststore.type=PEM
ssl.truststore.certificates=-----BEGIN CERTIFICATE-----\n\
```

The key of that properties file is encrypted with the password of the keystore it came from, so `ssl.key.password` goes with it; `--output-password ""` writes it in clear instead.

`playground tools cert inspect --file <certificate>.pem --key <key>.pem --purpose client` checks that the key belongs to the certificate, that the chain is in the right order and that nothing expired.

## Related examples

* [`other/mtls-principal-mapping`](../mtls-principal-mapping/README.md): `ssl.principal.mapping.rules` and the ACLs of a client certificate.
* [`other/connect-rest-api-mtls-basic-auth`](../connect-rest-api-mtls-basic-auth/README.md): mTLS on the Connect REST API.
* [`other/certificate-expiry-rotation`](../certificate-expiry-rotation/README.md): what an expired certificate looks like, and rotating the one of a broker without restarting it.

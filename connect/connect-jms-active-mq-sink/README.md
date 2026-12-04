# JMS ActiveMQ Sink connector

## Objective

Quickly test the [JMS Sink](https://docs.confluent.io/kafka-connectors/jms-sink/current/overview.html) connector with ActiveMQ, using the ActiveMQ Docker [image](https://hub.docker.com/r/rmohr/activemq/) and the `activemq-all` 5.15.4 client.

## Prerequisites

With CP 8.x, the JMS Sink connector version must be 2.1.16 or later (the script exits with code 111 otherwise).

## How to run

```bash
playground run -f jms-active-mq-sink.sh
```

| Script | Description |
| --- | --- |
| `jms-active-mq-sink.sh` | JMS sink writing to ActiveMQ queue `DEV.QUEUE.1` |
| `jms-active-mq-sink-ssl.sh` | Same over TLS (`ssl://activemq:61617`), without client certificate |

The ActiveMQ UI is reachable at [http://127.0.0.1:8161](http://127.0.0.1:8161) (`admin`/`admin`).

## What the script does

1. Downloads `activemq-all-5.15.4.jar` if needed and copies it into the JMS Sink connector `lib` folder.
2. (`ssl` variant only) Generates keys and certificates for `connect` and `activemq` in `security/` with `security/certs-create.bash`, run inside the `rmohr/activemq:5.15.9` image.
3. Starts ActiveMQ alongside the plaintext environment.
4. Produces the message `This is my message` to topic `sink-messages` with `playground topic produce`.
5. Creates the `jms-active-mq-sink` connector (`java.naming.provider.url=tcp://activemq:61616`, `ssl://activemq:61617` in the `ssl` variant, `jms.destination.type=queue`, `jms.destination.name=DEV.QUEUE.1`, String converters).
6. Browses queue `DEV.QUEUE.1` with `playground mq get` (Jolokia, the message stays in the queue) and checks that it is `This is my message`.

## TLS setup details (`jms-active-mq-sink-ssl.sh`)

The JMS connector has **no `ssl.*` settings**: TLS is configured on the JVM of the Connect worker, and the connector only points at an `ssl://` URL in `java.naming.provider.url`. With encryption alone, the broker never asks for a client certificate, so the worker needs a trust store and no key store.

Certificates for `connect` and `activemq` are generated in `security/` by `security/certs-create.bash`, and ActiveMQ is started with [`activemq-ssl.xml`](activemq-ssl.xml), mounted as `/opt/apache-activemq-5.15.9/conf/activemq.xml`:

```xml
<transportConnector name="ssl" uri="ssl://0.0.0.0:61617?trace=true" />
```

```xml
<sslContext>
    <sslContext keyStore="file:/tmp/kafka.activemq.keystore.jks" keyStorePassword="confluent" />
</sslContext>
```

`needClientAuth` is absent (it defaults to `false`), and the broker has no trust store since it verifies no client certificate.

The Connect worker only gets the trust store:

```yaml
      KAFKA_OPTS: "-Djavax.net.ssl.trustStore=/tmp/truststore.jks -Djavax.net.ssl.trustStorePassword=confluent"
```

A worker without that trust store fails the handshake with `javax.net.ssl.SSLHandshakeException: ... unable to find valid certification path to requested target`, so the data flowing is the proof that TLS worked: the `ssl://activemq:61617` URL has no plaintext fallback. `java.naming.security.principal` and `java.naming.security.credentials` are still the ActiveMQ user, which TLS does not replace here.

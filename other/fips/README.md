# FIPS 140-3 mode: Confluent Server brokers and KRaft controllers

## Description

Confluent Platform can run in FIPS mode ([Security Compliance in Confluent Platform](https://docs.confluent.io/platform/current/security/compliance.html)):

> FIPS 140-3 is supported starting with Confluent Platform 8.2

> The following Confluent Platform components support FIPS 140-2 and FIPS 140-3 compliance when configured to run in
> FIPS mode: Confluent Server brokers, Schema Registry, ksqlDB, Kafka Connect, KRaft controllers, Metadata Service (MDS)

The example runs the brokers and the KRaft controllers in FIPS 140-3 mode, on top of the
[2way-ssl environment](../../environment/2way-ssl/README.md) (`docker-compose.2way-ssl.yml`). Nothing special is needed:
the Bouncy Castle FIPS jars (`bc-fips`, `bctls-fips`, `bcpkix-fips`, `bcutil-fips`) and the provider classes are in the
regular `confluentinc/cp-server` image ("provided as part of the distribution"), and no license key is required.

Schema Registry, Connect and Control Center are not switched to FIPS mode: "Any cipher suites for TLS connections from
ksqlDB, Connect, Confluent Control Center, or Schema Registry to a broker are enforced by the broker".

### What changes compared with a TLS cluster

| | 2way-ssl | FIPS 140-3 (this example) |
| --- | --- | --- |
| FIPS mode | | `enable.fips=true`, `enable.fips.mode=fips-140-3` (the default mode since 8.2) |
| Security providers | JDK (SunJSSE) | `security.providers=io.confluent.kafka.security.fips.provider.BcFipsProviderCreator,io.confluent.kafka.security.fips.provider.BcFipsJsseProviderCreator` |
| Keystores / truststores | PKCS12 | BCFKS ("Only the BCFKS keystore is FIPS-compliant"), `ssl.keymanager.algorithm=PKIX`, `ssl.trustmanager.algorithm=PKIX` |
| TLS versions | JDK defaults | `ssl.enabled.protocols=TLSv1.3,TLSv1.2` |
| Cipher suites | JDK defaults | `ssl.cipher.suites=TLS_AES_128_GCM_SHA256,TLS_AES_256_GCM_SHA384,TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384` |
| `CONTROLLER` listener | `PLAINTEXT` | `SSL`: "Kafka listener security protocols must be configured as SASL_SSL or SSL", the controller listener included |

The docs example uses `TLS_ECDHE_ECDSA_WITH_AES_128_GCM_SHA256`, which needs an ECDSA certificate: the certificates of the
environment are RSA, hence the `ECDHE_RSA` suites.

When FIPS is enabled, the broker and the controller check their configuration at startup and do not start otherwise:

> Confluent Platform will not start if the specified TLS version and cipher suites are not FIPS-compliant.

The checks are per listener (`ConfluentFipsValidator` of the cp-server image): security protocol `SSL` or `SASL_SSL`,
TLS versions in `TLSv1.2` / `TLSv1.3`, cipher suites in the FIPS 140-3 list. A failed check is logged as
`FIPS fips-140-3 Configuration Error, invalid broker protocols: …`, `… invalid TLS versions: …` or
`… invalid cipher suites: …`. When it passes, the broker and the controller log:

```text
INFO [ControllerServer id=4] FIPS mode enabled: true (kafka.server.ControllerServer)
INFO [BrokerServer id=1] FIPS mode enabled: true (kafka.server.BrokerServer)
```

### Keystores

`fips-keystores.bash` runs in a one-shot `fips-keystores` service (connect image: keytool, openssl and the BC FIPS jar)
before the brokers and the controllers, once the environment created its CA:

- the PKCS12 keystores of the brokers and of `client` are converted to BCFKS, with the command of the docs
  (`keytool -importkeystore … -deststoretype BCFKS -providerclass org.bouncycastle.jcajce.provider.BouncyCastleFipsProvider -providerpath bc-fips-*.jar`)
- the controllers had no certificate (their listener is `PLAINTEXT` in the environment): a BCFKS keystore is created
  for each of them (`keytool -genkeypair -storetype BCFKS …`), signed by the CA of the environment
- one BCFKS truststore with the CA

They go to a docker volume mounted on `/etc/kafka/fips`. The broker image builds `ssl.keystore.location` from
`/etc/kafka/secrets/<KAFKA_SSL_KEYSTORE_FILENAME>`, so the compose file uses `KAFKA_SSL_KEYSTORE_FILENAME: ../fips/kafka.broker.keystore.bcfks`.
The metrics reporter of the brokers and the client of the controllers to the inter-broker listener (balancer of
Self-Balancing Clusters) use the BCFKS client keystore too.

### Not covered

- Operating system FIPS mode: "Ensuring RHEL is in FIPS mode is a system-level configuration and may be required for
  full FIPS compliance in your environment". The containers run on the Docker host kernel
  (`/proc/sys/crypto/fips_enabled` is not 1): the Java side (FIPS providers, validation, cipher enforcement) works, it is
  not a certified FIPS deployment
- Schema Registry, Connect, ksqlDB, MDS and REST endpoints in FIPS mode
- Clients in FIPS mode ("Java clients require FIPS-compliant JSSE and JCA providers are installed"): the clients of the
  example use the JDK providers, the broker enforces the suites

## How to run

```bash
playground run -f other/fips/fips.sh
```

Confluent Platform 8.2 or later (exits with 111 otherwise), 2way-ssl environment only (exits with 111 on another one).

## What the example checks

1. the FIPS configuration of the broker (`playground container get-properties`), and `FIPS mode enabled: true` in the
   logs of the controller and the broker
2. TLS handshakes with the broker (`openssl s_client` from the connect container, as root because `client.key` is readable
   by its owner only, with the client certificate: `ssl.client.auth=required`):

   | Client offers | Result |
   | --- | --- |
   | TLSv1.3, `TLS_AES_128_GCM_SHA256` | ✅ accepted |
   | TLSv1.2, `ECDHE-RSA-AES256-GCM-SHA384` | ✅ accepted |
   | TLSv1.3, `TLS_CHACHA20_POLY1305_SHA256` (not FIPS approved) | ❌ `alert handshake failure` |
   | TLSv1.2, `ECDHE-RSA-CHACHA20-POLY1305` | ❌ `alert handshake failure` |
   | TLSv1.1 | ❌ `tlsv1 alert protocol version` |

3. Kafka clients (`playground topic produce`, Java console producer): the default settings and a client restricted to
   TLSv1.2 / `TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384` produce 10 records each; a client restricted to
   `TLS_CHACHA20_POLY1305_SHA256` is refused
4. the topic has the 20 accepted records and none of the refused client

Output of a run with CP 8.4.1:

```text
enable.fips=true
enable.fips.mode=fips-140-3
listener.security.protocol.map=SSL:SSL,CONTROLLER:SSL
security.providers=io.confluent.kafka.security.fips.provider.BcFipsProviderCreator,io.confluent.kafka.security.fips.provider.BcFipsJsseProviderCreator
ssl.cipher.suites=TLS_AES_128_GCM_SHA256,TLS_AES_256_GCM_SHA384,TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256,TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384
ssl.enabled.protocols=TLSv1.3,TLSv1.2
ssl.keymanager.algorithm=PKIX
ssl.keystore.type=BCFKS
ssl.trustmanager.algorithm=PKIX
ssl.truststore.type=BCFKS
INFO [ControllerServer id=4] FIPS mode enabled: true (kafka.server.ControllerServer)
INFO [BrokerServer id=1] FIPS mode enabled: true (kafka.server.BrokerServer)
✅ the broker and the controller started in FIPS 140-3 mode (the docs: with a non-compliant configuration, Confluent Platform will not start)
1️⃣ TLS handshakes with the broker (openssl s_client)
✅ accepted (-tls1_3 -ciphersuites TLS_AES_128_GCM_SHA256): Protocol version: TLSv1.3 Ciphersuite: TLS_AES_128_GCM_SHA256
✅ accepted (-tls1_2 -cipher ECDHE-RSA-AES256-GCM-SHA384): Protocol version: TLSv1.2 Ciphersuite: ECDHE-RSA-AES256-GCM-SHA384
✅ refused (-tls1_3 -ciphersuites TLS_CHACHA20_POLY1305_SHA256): tls alert handshake failure
✅ refused (-tls1_2 -cipher ECDHE-RSA-CHACHA20-POLY1305): tls alert handshake failure
✅ refused (-tls1_1 -cipher DEFAULT@SECLEVEL=0): tlsv1 alert protocol version
2️⃣ Kafka clients: the console producer / consumer of the playground (Java client, default JSSE provider)
📤 produced 10 records to topic fips-orders, took: 0min 1sec
📤 produced 10 records to topic fips-orders, took: 0min 1sec
A client restricted to TLS_CHACHA20_POLY1305_SHA256 (not FIPS approved): the broker refuses the handshake
✅ refused: SSL handshake failed (org.apache.kafka.clients.NetworkClient)
Caused by: javax.net.ssl.SSLHandshakeException: (handshake_failure) Received fatal alert: handshake_failure
3️⃣ The 20 accepted records are in the topic, the refused one is not
✅ 10 records from the default client, 10 from the TLSv1.2 AES-GCM client, none from the ChaCha20 client
✅ RESULT: SUCCESS for fips.sh (took: 1min 53sec)
```

## Commands

- `playground container get-properties -c broker`: the effective `kafka.properties` (`enable.fips`, `security.providers`, `ssl.*`)
- `playground container logs -c broker --grep "FIPS"`: the FIPS mode the broker started with, or why it refused to start
- `playground topic produce --producer-property ssl.cipher.suites=… --producer-property ssl.enabled.protocols=…`: a client restricted to a suite / a TLS version
- `playground tools cert inspect --file <keystore>`: the certificates of a JKS / PKCS12 keystore (not BCFKS)

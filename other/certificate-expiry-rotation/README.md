# Certificate expiry and rotation

## Objective

Two things every TLS Kafka deployment hits sooner or later:

* **rotate** the certificate of a broker **without restarting it** (`playground broker config set`), and
* what an **expired certificate** looks like — the exact error, so it is recognised in a support case.

## How to run

```bash
playground run -f certificate-expiry-rotation.sh
```

`2way-ssl` environment (the broker listener is TLS).

## What the script does

1. Creates a renewed broker keystore (valid 10 years) and installs it on broker 1 as a dynamic config — a live rotation, no restart. Producing a record proves the listener still works.
2. Creates a keystore whose certificate expired yesterday and tries to install it: the broker **refuses** it, because it validates a keystore with a real handshake before accepting it, and raises the same `certificate_expired` error a client would.
3. Produces again: the rejected install changed nothing, the renewed certificate is still served.
4. `playground tools cert inspect` flags the expired certificate.

## Rotating the certificate without a restart

`listener.name.<listener>.ssl.keystore.*` are **per-broker dynamic configs**: changing them makes the broker reload its keystore in place. The listener of the `2way-ssl` environment is named `ssl`:

```bash
playground broker config set --broker 1 --key listener.name.ssl.ssl.keystore.location --value /etc/kafka/app-secrets/kafka.broker-renewed.keystore.jks
playground broker config set --broker 1 --key listener.name.ssl.ssl.keystore.password --value confluent
playground broker config set --broker 1 --key listener.name.ssl.ssl.key.password --value confluent
```

Install the new keystore on each broker in turn, confirming with a produce, and no rolling restart is needed.

## The expiry error

When a keystore holds an expired certificate, the broker's dynamic-update validation fails with:

```text
org.apache.kafka.common.errors.InvalidRequestException: Invalid value ... Validation of dynamic config update
of SSLFactory failed: javax.net.ssl.SSLHandshakeException: (certificate_expired) PKIX path validation failed:
java.security.cert.CertPathValidatorException: validity check failed
```

which is the same `certificate_expired` / `PKIX path validation failed` a *client* raises when it connects to a broker whose certificate has expired (as `CertificateExpiredException: NotAfter: <date>` in the client's chain).

## Good to know

* **Rotate before expiry.** Once a broker certificate has actually expired, *every* TLS client is locked out — including the admin client used to change the config. There is then no live fix: the broker has to be restarted with a valid keystore. The dynamic update used here only works while a replacement is valid, so the rotation must happen *before* the old certificate expires. That is exactly why step 2 of the script cannot be recovered live, and why `playground tools cert inspect` matters.

* **The SANs must match on a dynamic keystore update.** The broker refuses a new keystore whose subject alternative names differ from the ones it currently serves:

```text
org.apache.kafka.common.errors.InvalidRequestException: ... Keystore SubjectAltNames do not match:
  existing={alias=broker, SAN=[[2, broker.kerberos-demo.local], [2, broker], [2, localhost]]},
  new={alias=broker, SAN=[[2, broker], [2, localhost]]}
```

  so `create-broker-cert.bash` reuses the exact SANs of the environment (`broker`, `broker.kerberos-demo.local`, `localhost`). The check stops a rotation from silently changing the identity of the broker.

* **A rejected rotation leaves the previous certificate in place**: the broker validates the candidate keystore *before* switching to it, so a bad keystore (expired, wrong SAN, wrong password) does not take the listener down.

* **Expiry is checked by the peer, against the peer's clock.** `playground tools cert inspect` reports the days left and warns when a certificate expires soon:

```text
❌ expiry of #1 (broker)        expired on 2026-12-03
⚠️  expiry of #1 (broker)        expires in 0 day(s), on 2026-12-05
```

* **To simulate a *future* expiry of an installed certificate**, move the clock of a client container forward with [`playground debug clock --container <client> --offset +Nd`](https://kafka-docker-playground.io/#/playground%20debug%20clock) — never the clock of a broker or of the Connect worker, which would break their own connections to the cluster.

## Related examples

* [`other/pem-keystores`](../pem-keystores/README.md): PEM instead of JKS keystores, and `playground tools cert convert` / `inspect`.
* [`other/mtls-principal-mapping`](../mtls-principal-mapping/README.md): a certificate renewal that changes the DN breaks the ACLs.

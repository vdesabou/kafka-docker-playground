# Splunk Sink connector

## Objective

Quickly test the [Splunk Sink](https://docs.confluent.io/kafka-connect-splunk-sink/current/overview.html) connector.

## Prerequisites

* With CP 8.x, connector version 2.2.0 or later.

## How to run

```bash
playground run -f splunk-sink.sh
```

Splunk UI is available at [127.0.0.1:8000](http://127.0.0.1:8000) (`admin`/`password`).

| Script | Description |
| --- | --- |
| `splunk-sink.sh` | JSON records sent as raw events (`JsonConverter`, schemaless) |
| `splunk-sink-formatted.sh` | Records already in HEC event format (`splunk.hec.json.event.formatted=true`, `StringConverter`), with indexed fields |
| `splunk-sink-ssl.sh` | HEC over HTTPS with a private CA, the server certificate validated with a truststore ([details](#hec-over-https)) |

## What the script does

1. Starts a Splunk container and waits for it to be ready.
2. Produces 3 JSON records to topic `splunk-qs`.
3. Creates the Splunk Sink connector sending to the HEC endpoint `http://splunk:8088`, index `main`.
4. Waits 80 seconds, then runs a `splunk search` in the `splunk` container and checks the events are indexed.

The HEC token `99582090-3ac3-4db1-9487-e17b17a05081` comes from `default.yml`:

```yaml
hec_token: 99582090-3ac3-4db1-9487-e17b17a05081
```

## HEC over HTTPS

Not supported with the `cfk` environment (the script exits 111): CFK mounts `splunk-hec.pem` from a read-only Kubernetes Secret, and splunk-ansible fails to `chown` it.

`splunk-sink-ssl.sh` generates a CA (`snakeoil-ca-1.crt`), a certificate for `splunk` (SAN `splunk`, `localhost`) and a truststore for `connect` in `security/` with `playground tools cert create`. HEC takes one PEM file holding the server certificate, its private key and the CA (`serverCert` of `inputs.conf`), built by the script:

```bash
sed -n '/-----BEGIN/,/-----END/p' splunk.certificate.pem splunk.key snakeoil-ca-1.crt > splunk-hec.pem
```

[`hec-ssl.yml`](hec-ssl.yml), merged by splunk-ansible over `default.yml` (`SPLUNK_DEFAULTS_URL: file:///tmp/defaults/hec-ssl.yml`), turns TLS on for HEC (splunk-ansible writes `enableSSL` and `serverCert` in `inputs.conf`):

```yaml
splunk:
  hec:
    ssl: True
    cert: /opt/splunk/etc/auth/hec/splunk-hec.pem
```

The script checks `https://localhost:8088/services/collector/health` with `curl --cacert security/snakeoil-ca-1.crt`, then creates the connector with certificate validation on:

```json
"splunk.hec.uri": "https://splunk:8088",
"splunk.hec.ssl.validate.certs": "true",
"splunk.hec.ssl.trust.store.path": "/tmp/truststore.jks",
"splunk.hec.ssl.trust.store.password": "confluent",
"splunk.hec.ssl.trust.store.type": "JKS"
```

Without the truststore (an `https://` URI, `splunk.hec.ssl.validate.certs` left at its default `true`), the connector is refused at creation, checked on this setup:

```text
Connector validation failed: Invalid Secure HTTP (HTTPS) configuration: splunk.hec.uri='https://splunk:8088',splunk.hec.ssl.validate.certs='true',splunk.hec.ssl.trust.store.path=''
```

## Known issues

* `splunk-sink-formatted.sh`: multi-valued indexed fields (e.g. `"cust_id":["000013935","000013936"]`) require a fix for [splunk/kafka-connect-splunk#444](https://github.com/splunk/kafka-connect-splunk/issues/444), so that case is commented out in the script.

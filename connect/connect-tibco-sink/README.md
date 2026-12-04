# TIBCO Sink connector

## Objective

Quickly test the [TIBCO Sink](https://docs.confluent.io/current/connect/kafka-connect-tibco/sink/index.html#quick-start) connector.

TIBCO EMS runs in a Docker image built from [mikeschippers/docker-tibco](https://github.com/mikeschippers/docker-tibco).

## Prerequisites

* With CP 8.x, connector version 2.1.16 or later.
* Download [TIBCO EMS Community Edition](https://www.tibco.com/resources/product-download/tibco-enterprise-message-service-community-edition--free-download) and put `TIB_ems-ce_8.5.1_linux_x86_64.zip` into the `docker-tibco` directory. If it is missing, the script tries to download it from the playground S3 bucket (Confluent employees only, with AWS credentials set). Confluent employees can also check this [link](https://confluent.slack.com/archives/C0116NM415F/p1636391410032900).

## How to run

```bash
playground run -f tibco-ems-sink.sh
```

## What the script does

1. Extracts `tibjms.jar` and `jms-2.0.jar` from the EMS zip (if not already present), copies `tibjms.jar` into the connector `lib` folder, and builds the `tibems:latest` Docker image for `linux/amd64` (first run only, it can take a while; emulated on Apple Silicon, the build log is `/tmp/tibems-build.log`).
2. Produces 10 string records to topic `sink-messages`.
3. Creates the TIBCO Sink connector writing to the EMS queue `connector-quickstart` on `tcp://tibco-ems:7222`.
4. Compiles and runs the TIBCO `tibjmsMsgConsumer` Java sample in the `tibco-ems` container and checks the 10 messages are received from the queue.

## TLS

```bash
playground run -f tibco-ems-sink-ssl.sh
```

Same scenario as above, but the connector reaches EMS over TLS:

1. `playground tools cert create` creates in `security/` a CA (`snakeoil-ca-1.crt`) and a server certificate for `tibco-ems` (CN `tibco-ems`, SANs `tibco-ems`, `localhost`) in the PKCS12 keystore `tibco-ems.keystore.p12` (password `confluent`).
2. [`tibemsd-ssl.conf`](tibemsd-ssl.conf), mounted as the `tibemsd.conf` of the server, adds the listener `ssl://7243` with that identity (`ssl_server_identity`, `ssl_password`), and keeps `tcp://7222` for the sample producer / consumer run inside the container. The server logs `Accepting connections on ssl://…:7243`.
3. `openssl s_client -connect localhost:7243` checks the certificate presented by the server:

```text
subject=C=US, ST=Ca, L=PaloAlto, O=CONFLUENT, OU=TEST, CN=tibco-ems
    Verify return code: 0 (ok)
```

4. The connector connects to `ssl://tibco-ems:7243`. It has no `tibco.ssl.*` settings: every `com.tibco.tibjms.*` key of the connector configuration is passed as it is to the `TibjmsConnectionFactory` of the TIBCO client, so TLS is configured with the client SSL properties (`TibjmsSSL`). The CA certificate is mounted in the `connect` container:

```json
"tibco.url": "ssl://tibco-ems:7243",
"com.tibco.tibjms.ssl.trusted_certs": "/tmp/snakeoil-ca-1.crt",
"com.tibco.tibjms.ssl.enable_verify_host": "true",
"com.tibco.tibjms.ssl.enable_verify_hostname": "true",
```

`enable_verify_hostname` compares the host of the URL with the certificate name: `ssl://localhost:7243` fails with `Failed to connect via SSL to [ssl://localhost:7243]` although the CA is trusted (CN `tibco-ems`), and a CA that did not sign the server certificate fails with `PKIX path building failed`.

The connector is named `tibco-ems-sink-ssl`.

## Queue creation

The queue `connector-quickstart` is not created with `tibemsadmin` as described in the Quick Start, because TIBCO Enterprise Message Service Community Edition does not contain it. Instead, the image ships `docker-tibco/queues.conf` in `/home/tibusr`, which contains:

```
>
sample

queue.sample

connector-quickstart
```

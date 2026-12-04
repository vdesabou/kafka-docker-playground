# JMS TIBCO Source connector

## Objective

Quickly test the [JMS Source](https://docs.confluent.io/kafka-connectors/jms-source/current/overview.html) connector with TIBCO Enterprise Message Service (EMS).

The TIBCO EMS docker image is built using [mikeschippers/docker-tibco](https://github.com/mikeschippers/docker-tibco).

## Prerequisites

Download [TIBCO EMS Community Edition](https://www.tibco.com/resources/product-download/tibco-enterprise-message-service-community-edition--free-download) and put `TIB_ems-ce_8.5.1_linux_x86_64.zip` into the `docker-tibco` directory.

If you're a Confluent employee, the zip file is downloaded automatically from the playground S3 bucket when AWS credentials are set (see this [link](https://confluent.slack.com/archives/C0116NM415F/p1636391410032900)).

With CP 8.x, the minimum supported connector version is 12.2.0 (the script exits with code 111 otherwise).

## How to run

```bash
playground run -f jms-tibco.sh
```

## What the script does

1. Extracts `tibjms.jar` and `jms-2.0.jar` from the TIBCO EMS zip, builds the `tibems:latest` docker image for `linux/amd64` (first run only; emulated on Apple Silicon, the build log is `/tmp/tibems-build.log`) and copies both jars into the `confluentinc-kafka-connect-jms` plugin `lib` folder.
2. Starts the environment with a TIBCO EMS container.
3. Sends EMS messages `m1` to `m5` to queue `connector-quickstart` with the `tibjmsMsgProducer` Java sample.
4. Creates the JMS source connector `jms-tibco-source` (`com.tibco.tibjms.naming.TibjmsInitialContextFactory`, `tibjmsnaming://tibco-ems:7222`).
5. Verifies that topic `from-tibco-messages` receives the messages with `playground topic consume`.
6. Asserts, with the `tibjmsMsgConsumer` sample, that queue `connector-quickstart` is empty, i.e. messages were acknowledged and deleted after being committed.

## TLS

```bash
playground run -f jms-tibco-ssl.sh
```

Same scenario as above, but the connector reaches EMS over TLS:

1. `playground tools cert create` creates in `security/` a CA (`snakeoil-ca-1.crt`) and a server certificate for `tibco-ems` (CN `tibco-ems`, SANs `tibco-ems`, `localhost`) in the PKCS12 keystore `tibco-ems.keystore.p12` (password `confluent`).
2. [`tibemsd-ssl.conf`](tibemsd-ssl.conf), mounted as the `tibemsd.conf` of the server, adds the listener `ssl://7243` with that identity (`ssl_server_identity`, `ssl_password`), and keeps `tcp://7222` for the sample producer / consumer run inside the container. The server logs `Accepting connections on ssl://…:7243`.
3. `openssl s_client -connect localhost:7243` checks the certificate presented by the server:

```text
subject=C=US, ST=Ca, L=PaloAlto, O=CONFLUENT, OU=TEST, CN=tibco-ems
    Verify return code: 0 (ok)
```

4. The connector looks up the connection factory `SSLQueueConnectionFactory` over TLS (`tibjmsnaming://tibco-ems:7243`). The TIBCO JNDI properties are passed as they are in the connector configuration (the connector copies the settings it does not know into the JNDI `InitialContext`):

```json
"java.naming.provider.url": "tibjmsnaming://tibco-ems:7243",
"com.tibco.tibjms.naming.security_protocol": "ssl",
"com.tibco.tibjms.naming.ssl_trusted_certs": "/tmp/snakeoil-ca-1.crt",
"com.tibco.tibjms.naming.ssl_enable_verify_host": "true",
"com.tibco.tibjms.naming.ssl_enable_verify_hostname": "true",
"connection.factory.name": "SSLQueueConnectionFactory",
```

5. The JMS connection is opened with the factory returned by the lookup. The SSL factories of the image use `url = ssl://7243` and `ssl_verify_host = disabled` (no validation of the server certificate), so [`factories-ssl.conf`](factories-ssl.conf) replaces `factories.conf` with:

```ini
[SSLQueueConnectionFactory]
  type                  = queue
  url                   = ssl://tibco-ems:7243
  ssl_verify_host       = enabled
  ssl_verify_hostname   = enabled
  ssl_trusted           = /run/secrets/snakeoil-ca-1.pem
```

`ssl_trusted` is a path on the EMS server, not in the `connect` container: the server reads the CA certificate and sends it inside the factory (the factory returned by the lookup logs `Properties={com.tibco.tibjms.ssl.trusted_certs=[1, [B@…]`). `security/snakeoil-ca-1.crt` is therefore mounted in the `tibco-ems` container as `/run/secrets/snakeoil-ca-1.pem`. The two errors this avoids, at the lookup:

```text
# ssl_trusted names a file that exists only in the connect container
Caused by: javax.naming.ConfigurationException: File '/tmp/snakeoil-ca-1.pem' not found or access denied
# the format of the file comes from its extension, .crt is not recognised
Caused by: javax.naming.ConfigurationException: Invalid extension: unable to determine encoding type from file name '/tmp/snakeoil-ca-1.crt'
```

> [!NOTE]
> The JMS connectors take the name of the factory in `connection.factory.name` (default `ConnectionFactory`). A `jndi.connection.factory` setting is not a connector setting: it is only copied into the JNDI `InitialContext`, and the connector then looks up `ConnectionFactory` (`Looking up ConnectionFactory 'ConnectionFactory'` in the connect log), which connects with `tcp://tibco-ems:7222`, without TLS.

The connector is named `jms-tibco-source-ssl`.

## Notes

The queue `connector-quickstart` is not created with `tibemsadmin` because the TIBCO EMS Community Edition does not contain it. Instead, it is declared in [`docker-tibco/queues.conf`](docker-tibco/queues.conf), copied to `/home/tibusr` in the image:

```text
>
sample

queue.sample

connector-quickstart
```

The connection factory is declared in [`docker-tibco/factories.conf`](docker-tibco/factories.conf):

```text
[ConnectionFactory]
  type                  = generic
  url                   = tcp://7222
```

Example of record:

```text
Struct{messageID=ID:E4EMS-SERVER.15DA9975B3:1,messageType=text,timestamp=1571395609724,deliveryMode=2,destination=Struct{destinationType=queue,name=connector-quickstart},redelivered=false,expiration=0,priority=4,properties={JMSXDeliveryCount=Struct{propertyType=integer,integer=1}},text=m1}
```

## Credits

[mikeschippers/docker-tibco](https://github.com/mikeschippers/docker-tibco)

## Benchmark

[`benchmark-load.bash`](benchmark-load.bash) sends messages to the destination of the connector with `BenchmarkJmsProducer` (`tools/benchmark-jms`), run in the `tibco-ems` container with the TIBCO client jars and the JNDI settings of the connector (transactions of 1000 messages), for [`playground connector benchmark`](https://kafka-docker-playground.io/#/playground%20connector%20benchmark). Once the example is running:

```bash
# time to consume a backlog of 1M messages
playground connector benchmark --nb-records 1000000

# same with one persistent send per message instead of transactions of 1000
playground connector benchmark --nb-records 100000 --shape small-txn

# throughput during 2 minutes while batches of 10000 messages are sent
playground connector benchmark --mode steady --duration 2m --nb-records 10000
```

The connector is paused while the messages are sent, then resumed, and the benchmark measures the time it takes to consume them. A topic (publish/subscribe) can only be measured with `--mode steady`: a paused subscriber does not keep the backlog in the broker.

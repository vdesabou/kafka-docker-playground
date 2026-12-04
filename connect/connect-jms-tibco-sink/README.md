# JMS TIBCO Sink connector

## Objective

Quickly test the [JMS Sink](https://docs.confluent.io/kafka-connectors/jms-sink/current/overview.html) connector with TIBCO Enterprise Message Service (EMS).

The TIBCO EMS docker image is built using [mikeschippers/docker-tibco](https://github.com/mikeschippers/docker-tibco).

## Prerequisites

Download [TIBCO EMS Community Edition](https://www.tibco.com/resources/product-download/tibco-enterprise-message-service-community-edition--free-download) and put `TIB_ems-ce_8.5.1_linux_x86_64.zip` into the `docker-tibco` directory.

If you're a Confluent employee, the zip file is downloaded automatically from the playground S3 bucket when AWS credentials are set (see this [link](https://confluent.slack.com/archives/C0116NM415F/p1636391410032900)).

With CP 8.x, the minimum supported connector version is 2.1.16 (the script exits with code 111 otherwise).

## How to run

```bash
playground run -f jms-tibco-ems-sink.sh
```

## What the script does

1. Extracts `tibjms.jar` and `jms-2.0.jar` from the TIBCO EMS zip, builds the `tibems:latest` docker image for `linux/amd64` (first run only; emulated on Apple Silicon, the build log is `/tmp/tibems-build.log`) and copies `tibjms.jar` into the `confluentinc-kafka-connect-jms-sink` plugin `lib` folder.
2. Starts the environment with a TIBCO EMS container.
3. Produces 10 messages to topic `sink-messages` with `playground topic produce`.
4. Creates the JMS sink connector `jms-tibco-ems-sink` (`com.tibco.tibjms.naming.TibjmsInitialContextFactory`, `tibjmsnaming://tibco-ems:7222`, `QueueConnectionFactory`).
5. Verifies that the messages are in EMS queue `connector-quickstart` by running the `tibjmsMsgConsumer` Java sample inside the `tibco-ems` container.

## TLS

```bash
playground run -f jms-tibco-ems-sink-ssl.sh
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

The connector is named `jms-tibco-ems-sink-ssl`.

## Notes

The queue `connector-quickstart` is not created with `tibemsadmin` because the TIBCO EMS Community Edition does not contain it. Instead, it is declared in [`docker-tibco/queues.conf`](docker-tibco/queues.conf), copied to `/home/tibusr` in the image:

```text
>
sample

queue.sample

connector-quickstart
```

Example of output of `tibjmsMsgConsumer`:

```text
Received message: TextMessage={ Header={ JMSMessageID={ID:E4EMS-SERVER.16093EAD44:57} JMSDestination={Queue[connector-quickstart]} JMSReplyTo={null} JMSDeliveryMode={PERSISTENT} JMSRedelivered={false} JMSCorrelationID={null} JMSType={null} JMSTimestamp={Thu May 06 13:16:18 UTC 2021} JMSDeliveryTime={Thu May 06 13:16:18 UTC 2021} JMSExpiration={0} JMSPriority={4} } Properties={ JMSXDeliveryCount={Integer:1} } Text={16} }
```

## Credits

[mikeschippers/docker-tibco](https://github.com/mikeschippers/docker-tibco)

# JMS Solace Source connector

## Objective

Quickly test the [JMS Source](https://docs.confluent.io/kafka-connectors/jms-source/current/overview.html) connector with a Solace PubSub+ broker.

## Prerequisites

With CP 8.x, the minimum supported connector version is 12.2.0 (the script exits with code 111 otherwise).

## How to run

```bash
playground run -f jms-solace-source.sh
```

Solace UI is available at [127.0.0.1:8080](http://127.0.0.1:8080) (`admin`/`admin`).

## What the script does

1. Downloads `sol-jms-10.6.4.jar` and `commons-lang-2.6.jar` and copies them into the `confluentinc-kafka-connect-jms` plugin `lib` folder.
2. Starts the environment with a Solace PubSub+ container and waits for it to be ready.
3. Creates queue `connector-quickstart` in the `default` Message VPN with the Solace CLI script [`create_queue_cmd`](create_queue_cmd).
4. Creates topic `source-messages` with `message.timestamp.type=LogAppendTime` (otherwise records get `CreateTime:0`).
5. Publishes 3 messages to the queue through the Solace REST endpoint (`http://localhost:9000/Queue/connector-quickstart`).
6. Creates the JMS source connector `jms-solace-source` (`com.solacesystems.jndi.SolJNDIInitialContextFactory`, `smf://solace:55555`, connection factory `/jms/cf/default`).
7. Verifies that topic `source-messages` receives 3 messages with `playground topic consume`.
8. Asserts with `playground mq wait --max-expected-messages 0` (Solace SEMP v2 monitoring API) that queue `connector-quickstart` is empty, i.e. messages were acknowledged and deleted after being committed.

Example of record:

```text
Struct{messageID=1000,messageType=text,timestamp=0,deliveryMode=2,destination=Struct{destinationType=queue,name=connector-quickstart},redelivered=false,expiration=0,priority=0,properties={JMS_Solace_isXML=Struct{propertyType=boolean,boolean=false}, JMS_Solace_DeliverToOne=Struct{propertyType=boolean,boolean=false}, JMS_Solace_DeadMsgQueueEligible=Struct{propertyType=boolean,boolean=false}, JMS_Solace_ElidingEligible=Struct{propertyType=boolean,boolean=false}, Solace_JMS_Prop_IS_Reply_Message=Struct{propertyType=boolean,boolean=false}, JMS_Solace_HTTPContentType=Struct{propertyType=string,string=text/plain}, JMSXDeliveryCount=Struct{propertyType=integer,integer=1}},text=m1}
```

## SMF over TLS

```bash
playground run -f jms-solace-source-ssl.sh
```

Same scenario as above, but the connector reaches the broker over TLS:

1. `playground tools cert create` creates in `security/` a CA (`snakeoil-ca-1.crt`), a server certificate for `solace` (SANs `solace`, `localhost`) and a keystore / truststore for `connect` (password `confluent`).
2. The broker takes one PEM file holding the server certificate and its private key: `tls_servercertificate_filepath: /run/secrets/solace-server.pem` (environment of the `solace` container, [`docker-compose.plaintext.ssl.yml`](docker-compose.plaintext.ssl.yml)) enables its TLS services, SMF over TLS on port 55443.
3. `openssl s_client -connect localhost:55443` checks the certificate presented by the broker:

```text
subject=C=US, ST=Ca, L=PaloAlto, O=CONFLUENT, OU=TEST, CN=solace
    Verify return code: 0 (ok)
```

4. The connector looks up the connection factory and connects to `smfs://solace:55443`. The Solace JNDI properties are passed as they are in the connector configuration (the connector copies the settings it does not know into the JNDI `InitialContext`), and the truststore validates the server certificate:

```json
"java.naming.provider.url": "smfs://solace:55443",
"Solace_JMS_SSL_ValidateCertificate": "true",
"Solace_JMS_SSL_TrustStore": "/tmp/truststore.jks",
"Solace_JMS_SSL_TrustStorePassword": "confluent",
"Solace_JMS_SSL_TrustStoreFormat": "jks",
```

No keystore is needed: the broker does not ask for a client certificate.

The connector is named `jms-solace-source-ssl`.

## Benchmark

[`benchmark-load.bash`](benchmark-load.bash) sends messages to the destination of the connector through the REST messaging port of the broker (`curl`, keep-alive, 16 parallel transfers), for [`playground connector benchmark`](https://kafka-docker-playground.io/#/playground%20connector%20benchmark). Once the example is running:

```bash
# time to consume a backlog of 1M messages
playground connector benchmark --nb-records 1000000

# throughput during 2 minutes while batches of 10000 messages are sent
playground connector benchmark --mode steady --duration 2m --nb-records 10000
```

The connector is paused while the messages are sent, then resumed, and the benchmark measures the time it takes to consume them. A topic (publish/subscribe) can only be measured with `--mode steady`: a paused subscriber does not keep the backlog in the broker.

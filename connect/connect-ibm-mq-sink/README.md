# IBM MQ Sink connector

## Objective

Quickly test the [IBM MQ Sink](https://docs.confluent.io/kafka-connectors/ibmmq-sink/current/overview.html) connector.

IBM MQ runs with the Docker [image](https://github.com/ibm-messaging/mq-container) `icr.io/ibm-messaging/mq`.

## Prerequisites

None: on the first run, the scripts download the IBM MQ classes for JMS ([`com.ibm.mq:com.ibm.mq.allclient:9.3.4.0`](https://central.sonatype.com/artifact/com.ibm.mq/com.ibm.mq.allclient/9.3.4.0)) as `com.ibm.mq.allclient.jar` and the JMS 2.0 API ([`javax.jms:javax.jms-api:2.0.1`](https://central.sonatype.com/artifact/javax.jms/javax.jms-api/2.0.1)) as `jms.jar` from Maven Central into this folder, and add them to the connector `lib` folder. The IBM MQ client is published by IBM under the [IBM International Program License Agreement](https://www14.software.ibm.com/cgi-bin/weblap/lap.pl?li_formnum=L-CNQA-A6QGAQ) (it is one of the IBM MQ redistributable components): by running the example you accept it. To use another IBM MQ client version, put your own `com.ibm.mq.allclient.jar` in this folder: an existing file is not downloaded again.

N.B: if you're a Confluent employee, please check this [link](https://confluent.slack.com/archives/C0116NM415F/p1636391410032900).

With CP 8+, the minimum supported connector version is 2.1.16: older `--connector-tag` values are skipped (exit code 111).

## How to run

```bash
playground run -f ibm-mq-sink.sh
```

| Script | Description |
| --- | --- |
| `ibm-mq-sink.sh` | Basic example, user/password authentication |
| `ibm-mq-sink-ssl.sh` | TLS encryption on channel `DEV.APP.SVRCONN` (truststore only) |
| `ibm-mq-sink-mtls.sh` | TLS encryption + mutual TLS authentication (`SSLCAUTH(REQUIRED)`, keystore + truststore, no user/password) |
| `ibm-mq-sink-eos.sh` | Exactly-once delivery (`exactly.once.enabled=true`) using offsets queue `KAFKA.OFFSETS.QUEUE` |

## What the script does

1. Downloads the IBM MQ client jars from Maven Central (first run only) and copies them to the connector.
2. For SSL/mTLS variants: generates certificates with `playground tools cert create` and configures TLS on channel `DEV.APP.SVRCONN` (mTLS also sets `SSLCAUTH(REQUIRED)` and refreshes security).
3. For the EOS variant: creates the exclusive local queue `KAFKA.OFFSETS.QUEUE` and grants user `app` access to it.
4. Produces 1 message to topic `sink-messages`.
5. Creates the IBM MQ sink connector to queue `DEV.QUEUE.1` of queue manager `QM1`.
6. Verifies the message is in the queue with `playground mq get` (`amqsbcg`).

# RabbitMQ Sink connector

## Objective

Quickly test the [RabbitMQ Sink](https://docs.confluent.io/kafka-connectors/rabbitmq-sink/current/overview.html) connector.

## Prerequisites

With CP 8.x, the minimum supported connector version is 1.8.0 (the script exits with code 111 otherwise).

## How to run

```bash
playground run -f rabbitmq-sink.sh
```

| Script | Description |
| --- | --- |
| `rabbitmq-sink.sh` | Basic example |
| `rabbitmq-sink-ssl.sh` | Same, with SSL on port `5671` (`rabbitmq.security.protocol=SSL`, certificates generated with `playground tools cert create`) |
| `rabbitmq-sink-mtls.sh` | Same, with mutual TLS: RabbitMQ requires a client certificate and the connector authenticates with `EXTERNAL`, without user name nor password (see [mTLS and EXTERNAL authentication](#mtls-and-external-authentication)) |

## What the script does

1. Starts the environment with a RabbitMQ container (`ssl` variant: first generates keystores, truststores and certificates for `connect` and `rabbitmq` in `security/`).
2. Creates exchange `exchange1` (direct), queue `queue1` and a binding with routing key `rkey1` with `rabbitmqadmin`.
3. Produces 10 messages to topic `rabbitmq-messages` with `playground topic produce`.
4. Creates the RabbitMQ sink connector `rabbitmq-sink` (exchange `exchange1`, routing key `rkey1`, `PERSISTENT` delivery mode).
5. Waits for the connector to consume all records with `playground connector show-lag`, then verifies with `playground mq get --queue queue1` (browsed and requeued) that the messages are in the queue.

Example of result:

```text
+-------------+-----------+---------------+---------+---------------+------------------+-------------+
| routing_key | exchange  | message_count | payload | payload_bytes | payload_encoding | redelivered |
+-------------+-----------+---------------+---------+---------------+------------------+-------------+
| rkey1       | exchange1 | 9             | 1       | 1             | string           | False       |
| rkey1       | exchange1 | 8             | 2       | 1             | string           | False       |
...
| rkey1       | exchange1 | 0             | 10      | 2             | string           | False       |
+-------------+-----------+---------------+---------+---------------+------------------+-------------+
```

## mTLS and EXTERNAL authentication

With `rabbitmq-sink-mtls.sh`, RabbitMQ requires a client certificate and derives the user name from it, so the connector sends no `rabbitmq.username` and no `rabbitmq.password` at all.

RabbitMQ is configured with [`ssl/rabbitmq-mtls.conf`](ssl/rabbitmq-mtls.conf), mounted as `/etc/rabbitmq/advanced.config`:

```erlang
{ssl_options, [{cacertfile,"/etc/rabbitmq/certs/ca.crt"},
               {certfile,  "/etc/rabbitmq/certs/server.pem"},
               {keyfile,   "/etc/rabbitmq/certs/server.key"},
               {verify,    verify_peer},
               {fail_if_no_peer_cert, true},
               {versions, ['tlsv1.2']}
              ]},
{auth_mechanisms, ['EXTERNAL', 'PLAIN', 'AMQPLAIN']},
{ssl_cert_login_from, common_name}
```

* `verify_peer` alone only validates a certificate **when the client sends one**: `fail_if_no_peer_cert` is what refuses a client that sends none.
* `EXTERNAL` comes from the `rabbitmq_auth_mechanism_ssl` plugin, enabled by the script with `rabbitmq-plugins enable rabbitmq_auth_mechanism_ssl`.
* `ssl_cert_login_from` defaults to `distinguished_name`, which would mean a RabbitMQ user literally named `CN=connect,OU=TEST,O=CONFLUENT,L=PaloAlto,ST=Ca,C=US`. With `common_name`, the user is `connect`, the CN of the certificate of the `connect` container.
* `PLAIN` is kept because `rabbitmqadmin` declares the exchange, the queue and the binding over the management API with `myuser`.

The script creates that user and **clears its password**, so it can only log in with its certificate, and the connector only has the TLS settings and the mechanism:

```json
"rabbitmq.security.protocol": "SSL",
"rabbitmq.sasl.mechanism": "EXTERNAL",
"rabbitmq.https.ssl.truststore.location": "/tmp/truststore.jks",
"rabbitmq.https.ssl.keystore.location": "/tmp/keystore.jks"
```

At the end, the script shows how RabbitMQ sees the connection, which is the proof that the identity comes from the certificate and not from a password:

```text
user	auth_mechanism	ssl	peer_cert_subject
connect	EXTERNAL	true	CN=connect,OU=TEST,O=CONFLUENT,L=PaloAlto,ST=Ca,C=US
```

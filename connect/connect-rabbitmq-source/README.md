# RabbitMQ Source connector

## Objective

Quickly test the [RabbitMQ Source](https://docs.confluent.io/kafka-connectors/rabbitmq-source/current/overview.html) connector.

## Prerequisites

With CP 8.x, the minimum supported connector version is 1.8.0 (the script exits with code 111 otherwise).

## How to run

```bash
playground run -f rabbitmq-source.sh
```

| Script | Description |
| --- | --- |
| `rabbitmq-source.sh` | Basic example |
| `rabbitmq-source-ssl.sh` | Same, with SSL on port `5671` (`rabbitmq.security.protocol=SSL`, certificates generated with `playground tools cert create`) |
| `rabbitmq-source-mtls.sh` | Same, with mutual TLS: RabbitMQ requires a client certificate and the connector authenticates with `EXTERNAL`, without user name nor password (see [mTLS and EXTERNAL authentication](#mtls-and-external-authentication)) |

## What the script does

1. Starts the environment with a RabbitMQ container and Python producer/consumer containers (`ssl` variant: first generates keystores, truststores and certificates for `connect` and `rabbitmq` in `security/`).
2. Sends 5 messages to RabbitMQ queue `myqueue` with the `rabbitmq-producer` container (`python /producer.py myqueue 5`), and waits for the 5 messages in the queue with `playground mq wait`.
3. Creates the RabbitMQ source connector `rabbitmq-source` (queue `myqueue` to topic `rabbitmq`).
4. Verifies that topic `rabbitmq` receives 5 messages with `playground topic consume`.
5. Asserts with `playground mq wait --queue myqueue --max-expected-messages 0` that queue `myqueue` is empty, i.e. all messages were acknowledged and removed.

Example of records:

```text
"´\u0001{\"id\": 0, \"body\": \"010101010101010101010101010101010101010101010101010101010101010101010\"}"
"´\u0001{\"id\": 1, \"body\": \"010101010101010101010101010101010101010101010101010101010101010101010\"}"
```

## mTLS and EXTERNAL authentication

With `rabbitmq-source-mtls.sh`, RabbitMQ requires a client certificate and derives the user name from it, so the connector sends no `rabbitmq.username` and no `rabbitmq.password` at all.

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
* `PLAIN` is kept for the `rabbitmq-producer` container, which publishes in plaintext on port `5672`.

The script then creates that user and **clears its password**, so it can only log in with its certificate:

```bash
playground container exec --container rabbitmq --command "rabbitmqctl add_user connect $(openssl rand -hex 16)"
playground container exec --container rabbitmq --command "rabbitmqctl clear_password connect"
playground container exec --container rabbitmq --command "rabbitmqctl set_permissions -p / connect '.*' '.*' '.*'"
```

and the connector only has the TLS settings and the mechanism:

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

## Notes

To consume all records of RabbitMQ queue `myqueue`:

```bash
playground container exec --container rabbitmq-consumer --command "bash -c \"python /consumer.py myqueue\""
```

## Benchmark

[`benchmark-load.bash`](benchmark-load.bash) publishes messages to the queue of the connector with the `producer.py` of the example (one connection). With the default `rabbitmq.prefetch.count` (500), a paused connector holds at most 500 messages, the backlog stays in the queue, for [`playground connector benchmark`](https://kafka-docker-playground.io/#/playground%20connector%20benchmark). Once the example is running:

```bash
# time to consume a backlog of 1M messages
playground connector benchmark --nb-records 1000000

# throughput during 2 minutes while batches of 10000 messages are sent
playground connector benchmark --mode steady --duration 2m --nb-records 10000
```

The connector is paused while the messages are sent, then resumed, and the benchmark measures the time it takes to consume them.

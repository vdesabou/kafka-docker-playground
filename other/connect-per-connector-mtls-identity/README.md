# mTLS: one certificate per connector (`consumer.override.ssl.keystore.*`)

## Description

With mTLS, a Connect worker authenticates to Kafka with its own certificate. To give each connector its own identity
(and its own ACLs), the connector overrides the keystore of its clients: `consumer.override.ssl.keystore.*` for a
sink, `producer.override.ssl.keystore.*` for a source (see [separate principals](https://docs.confluent.io/platform/current/connect/security.html#separate-principals)).
The truststore and `security.protocol=SSL` come from the worker config.

The example runs on [environment/2way-ssl](../../environment/2way-ssl/README.md) with the KRaft `StandardAuthorizer`
and `allow.everyone.if.no.acl.found=false` ([`docker-compose.2way-ssl.yml`](docker-compose.2way-ssl.yml)). The worker
(`User:connect`) is a super user: a connector that silently used the certificate of the worker would work without
any ACL, so the denied requests below show that the connector really uses its own certificate.

A `FileStreamSinkConnector` named `orders-sink` consumes topic `orders` with the certificate
`CN=orders-sink,OU=TEST,O=CONFLUENT,L=PaloAlto,ST=Ca,C=US`, signed by the CA of the environment (created with
[`../mtls-principal-mapping/create-client-cert.bash`](../mtls-principal-mapping/create-client-cert.bash)). The rule
of the environment (`RULE:^CN=(.*?),OU=TEST.*$/$1/,DEFAULT`) maps it to `User:orders-sink`.

```json
"consumer.override.ssl.keystore.location": "/etc/kafka/app-secrets/kafka.orders-sink.keystore.jks",
"consumer.override.ssl.keystore.password": "confluent",
"consumer.override.ssl.key.password": "confluent"
```

The example checks, in order, the errors met when setting this up:

1. **The `Principal` override policy refuses it.** `connector.client.config.override.policy=Principal` only lets a
   connector override `sasl.jaas.config`, `sasl.mechanism` and `security.protocol`: fine for SASL, not for mTLS.
   The connector is refused at creation:

   ```text
   The 'Principal' policy does not allow 'ssl.keystore.location' to be overridden in the connector configuration.
   The 'Principal' policy does not allow 'ssl.keystore.password' to be overridden in the connector configuration.
   The 'Principal' policy does not allow 'ssl.key.password' to be overridden in the connector configuration.
   ```

   The worker needs `All` (the Kafka default since 3.0) or a custom `ConnectorClientConfigOverridePolicy`. It is a
   worker config: the example recreates the worker with `playground container set-environment-variables`.

2. **No ACL for the connector principal.** The task fails with
   `org.apache.kafka.common.errors.TopicAuthorizationException: Not authorized to access topics: [orders]`, and the
   authorizer log of the broker (`kafka.authorizer.logger=INFO`) shows the principal it computed:

   ```text
   INFO Principal = User:orders-sink is Denied operation = DESCRIBE from host = 192.168.96.7 on resource = Topic:LITERAL:orders for request = Metadata with resourceRefCount = 1 based on rule DefaultDeny (kafka.authorizer.logger)
   ```

3. **ACL on the topic only.** A sink connector consumes in group `connect-<connector name>`: the task now fails with
   `org.apache.kafka.common.errors.GroupAuthorizationException: Not authorized to access group: connect-orders-sink`
   (the broker denies `DESCRIBE` on `Group:LITERAL:connect-orders-sink` for `FindCoordinator`).

4. **ACL on the consumer group.** The task restarts and the 5 records land in `/tmp/orders.txt` of the `connect`
   container.

```bash
kafka-acls --bootstrap-server broker:9092 --command-config /etc/kafka/secrets/client_without_interceptors.config --add --allow-principal User:orders-sink --operation READ --operation DESCRIBE --topic orders
kafka-acls --bootstrap-server broker:9092 --command-config /etc/kafka/secrets/client_without_interceptors.config --add --allow-principal User:orders-sink --operation READ --group connect-orders-sink
```

Not covered here, and still on the worker identity: the internal topics of the worker (configs, offsets, status),
and the consumer monitoring interceptor of the `2way-ssl` environment, whose `confluent.monitoring.interceptor.ssl.*`
settings are not overridden. A dead letter queue is written by a producer (and created by an admin client)
built with the `producer.override.*` (`admin.override.*`) settings of the connector: with a DLQ, override those
keystores too and give the matching ACLs on the DLQ topic (not run by this example).

## How to run

```bash
playground run -f connect-per-connector-mtls-identity.sh
```

With CP 8 or later (KRaft `StandardAuthorizer`), the script exits with code 111 otherwise.

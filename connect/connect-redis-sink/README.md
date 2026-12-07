# Redis Sink connector

## Objective

Quickly test the [Redis Sink](https://docs.confluent.io/kafka-connectors/redis/current/overview.html) connector (`com.github.jcustenborder.kafka.connect.redis.RedisSinkConnector`).

## Prerequisites

With CP 8.x, connector version 0.0.7 or later is required (the script exits with code 111 otherwise).

## How to run

```bash
playground run -f redis-sink.sh
```

The Redis UI can be accessed at [http://localhost:5540/](http://localhost:5540/).

## What the script does

1. Starts the environment with a Redis container.
2. Produces 3 messages (keys `key1` to `key3`, values `value1` to `value3`) to topic `users` with `playground topic produce`.
3. Creates the Redis sink connector `redis-sink` (`redis.hosts=redis:6379`, string key and value converters).
4. Checks that Redis database 1 (the connector default `redis.database`) contains the data keys and the offset key `__kafka.offset.users.0`, and that `key1` is `value1`.

Note: the connector writes to database 1, so pass `-n 1` to `redis-cli`:

```bash
playground container exec --container redis --command "redis-cli -n 1 GET key1"
playground container exec --container redis --command "redis-cli -n 1 GET __kafka.offset.users.0"
```

## TLS with client certificates (mTLS) and a password

```bash
playground run -f redis-sink-mtls.sh
```

Not supported with the `cfk` environment (the script exits 111): CFK skips the folder mounts of extra services, so the `security/` folder never reaches the redis pod.

1. `playground tools cert create` creates in `security/` a CA (`snakeoil-ca-1.crt`), a server certificate for `redis` (SANs `redis`, `localhost`), and a keystore and truststore for `connect` (password `confluent`).
2. Redis runs with TLS only and requires a client certificate signed by the CA, plus a password for the `default` user ([`docker-compose.plaintext.mtls.yml`](docker-compose.plaintext.mtls.yml)):

```text
redis-server --port 0 --tls-port 6379 --tls-cert-file /tls/redis.crt --tls-key-file /tls/redis-server.key
             --tls-ca-cert-file /tls/snakeoil-ca-1.crt --tls-auth-clients yes --requirepass redis-secret
```

3. `openssl s_client -connect localhost:6379` checks the server certificate (`subject=… CN=redis`, `Verify return code: 0 (ok)`), `redis-cli` without a client certificate is refused (`Error: Server closed the connection`), and with one it gets `PONG`.
4. The connector connects with its certificate and the password:

```json
"redis.ssl.enabled": "true",
"redis.ssl.truststore.path": "/tmp/truststore.jks",
"redis.ssl.truststore.password": "confluent",
"redis.ssl.keystore.path": "/tmp/keystore.jks",
"redis.ssl.keystore.password": "confluent",
"redis.password": "redis-secret",
```

5. The data is checked with `redis-cli --tls` and the client certificate of `connect`.

The connector has no username setting: `redis.password` authenticates the `default` user (`AUTH <password>`), so a Redis ACL user other than `default` cannot be used.

The connector connects to Redis when its configuration is validated, so a wrong setting is refused at creation with `Connector configuration is invalid and contains the following 1 error(s): Could not connect to the Redis hosts(s)`. The cause is in the connect log:

| Configuration | Cause in the connect log |
| --- | --- |
| no `redis.ssl.keystore.*` | `javax.net.ssl.SSLHandshakeException: (certificate_required) Received fatal alert: certificate_required` |
| wrong `redis.password` | `io.lettuce.core.RedisCommandExecutionException: WRONGPASS invalid username-password pair or user is disabled.` |

# Cassandra Sink connector

## Objective

Quickly test the [Cassandra Sink](https://docs.confluent.io/kafka-connectors/cassandra/current/overview.html) connector.

Cassandra `3.0` is used.

## Prerequisites

With CP 8.0+, connector version 2.0.11 or later is required when `--connector-tag` is set (the script exits with code `111` otherwise).

## How to run

```bash
playground run -f cassandra-sink.sh
```

| Script | Description |
| --- | --- |
| `cassandra-sink.sh` | Cassandra sink connector writing to keyspace `test` |
| `cassandra-sink-ssl.sh` | Same, over TLS (server certificate validated with a truststore) with password authentication and a dedicated role `connect` |

## What the script does

1. Starts the environment with a `cassandra` container and waits until `cqlsh` answers.
2. Reads the data center name from `system.local`, required by `cassandra.local.datacenter` with connector 2.0.x (see [Upgrading to version 2.0.x](https://docs.confluent.io/kafka-connectors/cassandra/current/overview.html#upgrading-to-version-2-0-x)).
3. Produces 10 Avro records to topic `topic1` with `playground topic produce`.
4. Creates the Cassandra sink connector (`io.confluent.connect.cassandra.CassandraSinkConnector`), using a `ValueToKey` transform on field `f1` to build the primary key.
5. Queries `test.topic1` with `cqlsh` and verifies the data is there.

Example of results:

```
 f1
---------
  value7
  value9
  value6
  value1
  value8
  value3
  value5
  value4
  value2
 value10

(10 rows)
```

## TLS and password authentication

```bash
playground run -f cassandra-sink-ssl.sh
```

Not supported with the `cfk` environment (the script exits 111): CFK skips the folder mounts of extra services, so the `security/` folder never reaches the cassandra pod.

1. `playground tools cert create` creates in `security/` a CA (`snakeoil-ca-1.crt`), a keystore with a server certificate for `cassandra` (SANs `cassandra`, `localhost`) and a truststore for `connect` (password `confluent`).
2. [`cassandra-ssl-entrypoint.bash`](cassandra-ssl-entrypoint.bash), the entrypoint of the `cassandra` container in [`docker-compose.plaintext.ssl.yml`](docker-compose.plaintext.ssl.yml), changes `cassandra.yaml` before starting Cassandra: `authenticator: PasswordAuthenticator`, `authorizer: CassandraAuthorizer`, and `client_encryption_options` with `enabled: true`, `optional: false` (TLS required) and the keystore.
3. `cqlsh` runs over TLS with the default superuser (`SSL_CERTFILE=/etc/cassandra/secrets/snakeoil-ca-1.crt SSL_VALIDATE=true cqlsh --ssl -u cassandra -p cassandra cassandra`), and `openssl s_client -connect localhost:9042` checks the certificate presented by the native protocol port:

```text
subject=C=US, ST=Ca, L=PaloAlto, O=CONFLUENT, OU=TEST, CN=cassandra
Verify return code: 0 (ok)
```

4. The role `connect` is created with `GRANT CREATE ON ALL KEYSPACES` (it gets all the permissions on the keyspace `test` it creates).
5. The connector connects with TLS and that role:

```json
"cassandra.security": "PASSWORD",
"cassandra.username": "connect",
"cassandra.password": "connect-secret",
"cassandra.ssl.enabled": "true",
"cassandra.ssl.truststore.path": "/tmp/truststore.jks",
"cassandra.ssl.truststore.password": "confluent",
```

The connector has no keystore setting, so Cassandra does not ask for a client certificate (`require_client_auth` stays `false`).

Errors of the connector on this setup (`connector: com.datastax.oss.driver.api.core.AllNodesFailedException: Could not reach any contact point`, then the cause):

| Configuration | Cause |
| --- | --- |
| `cassandra.ssl.enabled` is `false` | `Protocol initialization request, step 1 (OPTIONS): unexpected failure (com.datastax.oss.driver.api.core.connection.ClosedConnectionException: Unexpected error on channel)` |
| wrong `cassandra.password` | `AuthenticationException: Authentication error on node cassandra/<ip>:9042: server replied with 'Username and/or password are incorrect' to AuthResponse request` |

With `cassandra.ssl.enabled=true` and no `cassandra.ssl.truststore.path`, the connector does not fall back to the CA certificates of the JVM: it gives an empty path to the driver, which fails with `Error instantiating class DefaultSslEngineFactory (specified by advanced.ssl-engine-factory.class): Cannot initialize SSL Context`, `Caused by: java.io.IOException: Is a directory`.

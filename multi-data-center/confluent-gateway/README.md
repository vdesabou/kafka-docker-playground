# Confluent Gateway: routing, client switchover and authentication swapping

## Objective

Run [Confluent Gateway](https://docs.confluent.io/platform/current/gateway/overview.html) in front of the two clusters (`us` and `europe`) of the [mdc-plaintext](../../environment/mdc-plaintext) environment, and show:

* routing: client applications only know the address of a gateway route, never the brokers
* client switchover: the route moves from `us` to `europe` while the client configuration stays the same
* authentication swapping: clients authenticate to the gateway with SASL/PLAIN, the gateway reaches the plaintext cluster without credentials, and a wrong password is refused

From the docs:

* "Confluent Gateway is an Apache Kafka®-protocol-aware proxy solution that provides platform teams centralized control over Kafka infrastructure. It streamlines complex operations including migrations, upgrades, and disaster recovery, without requiring code changes or application restarts from application developers" ([Confluent Gateway for Confluent Platform](https://docs.confluent.io/platform/current/gateway/overview.html))
* "Confluent Gateway is now available as an add-on to Confluent Platform 8.4" ([Confluent Platform 8.4 release notes](https://docs.confluent.io/platform/current/release-notes/index.html)), "The add-on is based on Confluent Gateway 1.4" ([Confluent Gateway release notes](https://docs.confluent.io/platform/current/gateway/gateway-release-notes.html)). The examples exit with code 111 below CP 8.4.
* License: "The default Trial mode, which doesn't require a key, is limited to a maximum of four routes" ([Configure and Deploy Confluent Gateway using Docker](https://docs.confluent.io/platform/current/gateway/gateway-deploy.html)). This example uses Trial mode and two routes. Set `GATEWAY_LICENSES` on the `gateway` service for Enterprise mode.
* "Confluent Gateway does not support proprietary APIs from vendors. For example, Confluent Platform-specific APIs, such as CREATE_CLUSTER_LINKS or LIST_CLUSTER_LINKS, are not supported by Confluent Gateway": this example creates the cluster link directly on the brokers

## How to run

```bash
playground run -f confluent-gateway-switchover<tab>
playground run -f confluent-gateway-auth-swap<tab>
```

The image is `confluentinc/confluent-gateway:1.4.0` ([Docker Hub](https://hub.docker.com/r/confluentinc/confluent-gateway)). To pick another one, run `export CONFLUENT_GATEWAY_TAG=<tag>` first.

## Details of what the scripts do

### Configuration

The `gateway` container (see [docker-compose.mdc-plaintext.yml](docker-compose.mdc-plaintext.yml)) reads [gateway/gateway-us.yaml](gateway/gateway-us.yaml) through `GATEWAY_CONFIG_FILE`. It defines:

* two streaming domains, `us` (`broker-us:9092`) and `europe` (`broker-europe:9092`), and
* two routes, both on the `us` streaming domain at the start:

| Route | Client bootstrap | Security |
| --- | --- | --- |
| `switchover-route` | `gateway:19092` | `auth: passthrough`: credentials are forwarded unchanged (none on this plaintext cluster) |
| `auth-swap-route` | `gateway:29092` | `auth: swap`, client SASL/PLAIN (users in [gateway/gw-users.conf](gateway/gw-users.conf)), `clusterAuth: none: {}` |

Both routes use the `port` broker identification strategy (the default). Each broker gets its own port after the bootstrap port, from the `nodeIdRanges` of the streaming domain, so clients reach the brokers at `gateway:19093…` and `gateway:29093…`. The clients run in the `connect-us` container, on the same docker network, so no port is published on the host.

Liveness and metrics are on the admin port: `http://gateway:9190/livez` and `http://gateway:9190/metrics`.

### confluent-gateway-switchover.sh

1. Creates topic `gw-orders` in `us`, and a cluster link `gw-link` with a mirror topic in `europe`. The docs say replication (Cluster Linking, for example) happens outside the gateway.
2. Produces 10 records `before-switchover-*` through the gateway: `playground topic produce --cluster us --topic gw-orders --bootstrap-server gateway:19092` (only the console producer uses the gateway; the checks before it use the cluster of `--cluster`).
3. ✅ Reads the 10 records directly in `us` (`playground topic consume --cluster us --grep before-switchover --count`), then in the `europe` mirror.
4. Promotes the mirror topic in `europe` (`playground cluster-link mirror promote`) and waits for `STOPPED`.
5. Switches the route: "update the streamingDomain.name in the route". [gateway/gateway-europe.yaml](gateway/gateway-europe.yaml) differs from `gateway-us.yaml` only by `streamingDomain.name: europe` on `switchover-route`. Trial mode has no hot reload ("In Trial mode, or if Confluent Gateway keeps the current configuration, restart the container so that it loads the updated route"), so the script recreates the container with the new file:

   ```bash
   playground container set-environment-variables -c gateway --env "GATEWAY_CONFIG_FILE: /opt/gateway/gateway-europe.yaml"
   ```

   To go back to `us`: `playground container set-environment-variables -c gateway --restore-original-values`.
6. Produces 10 records `after-switchover-*` through the same `gateway:19092` (`--cluster europe` now, for the checks).
7. ✅ The 10 new records are in `europe` and none in `us`. `playground topic consume --bootstrap-server gateway:19092` reads all 20 records (10 mirrored, 10 new).

The docs warn: "Switching between clusters breaks message ordering", and recommend against a switchover for Kafka Streams applications.

### confluent-gateway-auth-swap.sh

1. Creates topic `gw-secure` in `us`.
2. ✅ `alice` / `alice-secret` ([client/alice.properties](client/alice.properties), `SASL_PLAINTEXT` + `PLAIN`) lists the topics through `gateway:29092` and sees `gw-secure`.
3. ✅ `alice` produces 10 records through the gateway. They are read directly in `us` (the broker has no authentication), then consumed back through the gateway:

   ```bash
   playground topic produce --cluster us --topic gw-secure --nb-messages 10 --bootstrap-server gateway:29092 \
       --producer-property security.protocol=SASL_PLAINTEXT --producer-property sasl.mechanism=PLAIN \
       --producer-property 'sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username="alice" password="alice-secret";'
   ```
4. ✅ `alice` with the wrong password `wrong-secret` ([client/alice-wrong-password.properties](client/alice-wrong-password.properties)) is refused: `kafka-topics` fails with a SASL authentication error, and a producer with these credentials writes nothing to the cluster.

In this example the broker is `PLAINTEXT`, so the cluster side of the swap is `none: {}`. The docs say: "In this mode, Confluent Gateway ignores the client ID and bypasses cluster authentication", and "Including a secret store in this configuration triggers a validation error". Swapping to SASL/PLAIN or SASL/OAUTHBEARER credentials on the cluster side needs a `secretStore` ([Configure Security for Confluent Gateway](https://docs.confluent.io/platform/current/gateway/gateway-security.html)). The docs list "SASL/PLAIN, SASL/OAUTHBEARER, or NONE" for the gateway → broker connection. SASL/SCRAM is supported for client → gateway connections only.

# Connection limits and connection creation rate quotas

## Objective

Quickly test how a broker limits the connections of its clients:

* [`max.connections.per.ip`](https://docs.confluent.io/platform/current/installation/configuration/broker-configs.html) and `max.connections.per.ip.overrides`: the number of connections from one IP address. From the docs: "New connections from the ip address are dropped if the limit is reached. This limit is broker-wide only and cannot be overridden per listener"
* the connection creation rate quota of a client IP ([KIP-612](https://cwiki.apache.org/confluence/display/KAFKA/KIP-612%3A+Ability+to+Limit+Connection+Creation+Rate+on+Brokers), `connection_creation_rate` on entity type `ips`): "If connection creation rate is reached for a specific IP address, the broker will delay processing the connection by an amount of time that brings the rate within the limit or 1 second, whichever is earliest. After the delay, if the per-IP quota is still violated, the connection will be cleaned up"

Related broker configs, not used by the script: `max.connections` (and `listener.name.<listener>.max.connections`, KIP-402: "Connections on the inter-broker listener are permitted even if broker-wide limit is reached") and `max.connection.creation.rate` (and `listener.name.<listener>.max.connection.creation.rate`, KIP-612 part 1: "Connections on the inter-broker listener will be throttled only when the listener-level rate limit is reached"). All four are dynamic with the update mode `cluster-wide` in the [broker configuration reference](https://docs.confluent.io/platform/current/installation/configuration/broker-configs.html).

A base for support repros: a client that cannot connect from one host while the others can, connections dropped by the broker, slow connection storms after a restart of many clients.

## Requirements

* CP 6.2 or later: the script exits with code 111 (skipped) before. The connection creation rate quota of an IP is the second part of KIP-612. The [Apache Kafka release notes](https://kafka.apache.org/community/downloads/) list "Enforce broker-wide and per-listener connection creation rate (KIP-612, part 1)" in 2.7.0 and "Limit broker connection creation rate" in 2.8.0, and "Based on Apache Kafka® 2.8, Confluent Platform 6.2" ([Confluent Platform 6.2](https://developer.confluent.io/learn-more/podcasts/confluent-platform-62-or-whats-new-in-this-release-updates/)). The docs I found do not say in which version `max.connections.per.ip` and its overrides became dynamic: the current reference says `cluster-wide`
* ZooKeeper or KRaft: everything goes through `--bootstrap-server` (`playground broker config`, `playground quota`)
* the plaintext environment only (exit 111 otherwise): the script opens raw TCP connections to its PLAINTEXT listeners

## How to run

```bash
playground run -f connection-rate-limits<tab>
```

## What the script does

The clients run in a container of their own, `client` (`docker-compose.plaintext.yml`), so that the limits set on its IP address never touch the connections of connect, schema-registry or control-center. `scripts/open-connections.sh` opens raw TCP connections from it and reports, for each one, whether the broker kept it or closed it; `scripts/kafka-client.sh` runs a real Kafka client (`kafka-broker-api-versions`).

1. without limit, 5 connections from `client` to `broker:29092` (the `HOST` listener) stay open
2. `playground broker config set --key max.connections.per.ip.overrides --value <client ip>:3` (dynamic, cluster-wide), then 5 connections kept 40 seconds: the broker closes the 4th and the 5th, and logs them:

   ```text
   connection 1: open
   connection 2: open
   connection 3: open
   connection 4: closed
   connection 5: closed
   INFO Rejected connection from /192.168.112.2, address already has the configured maximum of 3.0 connections. (kafka.network.DataPlaneAcceptor)
   ```

   While the 3 connections are open, a Kafka client of the same IP fails on `broker:29092`:

   ```text
   WARN [LegacyAdminClient clientId=admin-1] Bootstrap broker broker:29092 (id: -1 rack: null isFenced: false) disconnected (org.apache.kafka.clients.NetworkClient)
   java.lang.RuntimeException: Request METADATA failed on brokers [broker:29092 (id: -1 rack: null isFenced: false)]
   ```

   ⚠️ but the same client works on `broker:9092`, the inter-broker listener (`BROKER`): the broker did not apply the per-IP limit to it (seen with CP 8.4.1, KRaft). That's why the script tests the `HOST` listener: limit tests made on the inter-broker listener show nothing
3. removes the override: 5 connections stay open again
4. `playground quota set --ip <client ip> --connection-creation-rate 1`, then a burst of 30 connections opened at once: 11 kept, 19 delayed then closed by the broker. The rate is measured over the quota window (11 samples of 1 second by default), so a burst of 10 connections stayed under 1 per second and nothing was throttled:

   ```text
   Quota configs for ip '192.168.112.2' are connection_creation_rate=1.0
   connection 11: open
   connection 12: closed
   ...
   summary open=11 closed=19 seconds=14
   ```
5. removes the quota: the 30 connections of the same burst are accepted

## Use it in a repro

```bash
# the connections of one IP, one host name, or every IP (dynamic, cluster-wide)
playground broker config set --key max.connections.per.ip.overrides --value "<ip or host>:<n>"
playground broker config set --key max.connections.per.ip --value <n>
playground broker config delete --key max.connections.per.ip.overrides

# the connection creation rate quota of one IP, or of every IP
playground quota set --ip <ip> --connection-creation-rate <n>
playground quota set --all-ips --connection-creation-rate <n>
playground quota get --ip <ip>
playground quota delete --ip <ip>

# the rejected connections in the broker log
playground container logs -c broker --no-follow --grep "Rejected connection from"
```

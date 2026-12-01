# Cluster Linking

## Objective

Quickly test [Cluster Linking](https://docs.confluent.io/platform/current/multi-dc-deployments/cluster-linking/tutorial.html#cluster-linking-tutorial) between the two clusters of the `mdc-plaintext` environment, `us` and `europe`, with the [`playground cluster-link`](https://kafka-docker-playground.io/#/playground%20cluster-link) commands (`kafka-cluster-links`, `kafka-mirrors` and `kafka-configs --cluster-link` underneath).

| Script | Scenario |
| --- | --- |
| `start-plaintext.sh` | a destination-initiated link from us to europe: mirror topic, consumer offset sync, topic config and partition sync, promotion of the mirror topic |
| `start-plaintext-automatic-topic-creation.sh` | auto-create mirror topics with topic filters |
| `start-plaintext-migrate-sink-connector.sh` | migrate a sink connector from us to europe with consumer offset sync |
| `start-plaintext-bidirectional.sh` | a [bidirectional cluster link](https://docs.confluent.io/platform/current/multi-dc-deployments/cluster-linking/configs.html#bidirectional-cluster-linking), active-active (CP 7.5 or later) |
| `start-plaintext-source-initiated.sh` | a [source-initiated cluster link](https://docs.confluent.io/platform/current/multi-dc-deployments/cluster-linking/hybrid-cp.html), the source cluster behind a firewall (CP 7.8.0 or later on both sides) |

## How to run

```bash
playground run -f start-plaintext<tab>
playground run -f start-plaintext-bidirectional<tab>
playground run -f start-plaintext-source-initiated<tab>
```

## Bidirectional cluster link (`start-plaintext-bidirectional.sh`)

Both clusters have their own topic `orders`, written by the producers of their region (active-active). A cluster link named `bidirectional-link` is created on **both** clusters: the same name, and `link.mode=BIDIRECTIONAL` on both halves. Each half has a `cluster.link.prefix` named after the remote cluster, so the mirror topics do not clash with the local `orders`:

| Cluster | Link config | Topics |
| --- | --- | --- |
| us | `link.mode=BIDIRECTIONAL`, `bootstrap.servers=broker-europe:9092`, `cluster.link.prefix=europe.` | `orders` (local), `europe.orders` (mirror of `orders` of europe) |
| europe | `link.mode=BIDIRECTIONAL`, `bootstrap.servers=broker-us:9092`, `cluster.link.prefix=us.` | `orders` (local), `us.orders` (mirror of `orders` of us) |

```bash
playground cluster-link create --cluster us --link bidirectional-link --config link.mode=BIDIRECTIONAL --config bootstrap.servers=broker-europe:9092 --config cluster.link.prefix=europe.
playground cluster-link create --cluster europe --link bidirectional-link --config link.mode=BIDIRECTIONAL --config bootstrap.servers=broker-us:9092 --config cluster.link.prefix=us.
```

With a prefix, the mirror topic name starts with the prefix and `--source-topic` is required:

```bash
playground cluster-link mirror create --cluster europe --link bidirectional-link --mirror-topic us.orders --source-topic orders
```

The script waits for both halves of the link to be ACTIVE, produces 10 records to `orders` in each region, and checks:

1. the 10 records of us are in `us.orders` of europe, and the 10 records of europe in `europe.orders` of us
2. no mirror topic is mirrored back (no `us.europe.orders`, no `europe.us.orders`)
3. a mirror topic is read-only: producing to `us.orders` on europe fails

A consumer that needs every order of both regions subscribes to `orders` and to the mirror of the other region.

⚠️ From the docs: enabling a cluster link prefix disables the reverse commands for disaster recovery, and the prefix cannot be changed after the link is created.

## Source-initiated cluster link (`start-plaintext-source-initiated.sh`)

The pattern for a source cluster behind a firewall: the destination cluster never opens a connection to the source, the source opens it to the destination.

To show it, the script first blocks the connections opened by `broker-europe` (destination) to `broker-us:9092` (source) with `playground debug block-traffic --container broker-europe --destination broker-us --port 9092 --action start` (a `--dport 9092` rule: the replies to the connections opened by us still go through), and checks that `kafka-broker-api-versions --bootstrap-server broker-us:9092` fails from `broker-europe`.

Then it creates the two halves of the link, **destination first**:

| Order | Cluster | Link config |
| --- | --- | --- |
| 1 | europe (destination) | `link.mode=DESTINATION`, `connection.mode=INBOUND`, the cluster id of us, no `bootstrap.servers` |
| 2 | us (source) | `link.mode=SOURCE`, `connection.mode=OUTBOUND`, `bootstrap.servers=broker-europe:9092`, the cluster id of europe |

`--source-cluster` finds the cluster id of the other cluster and passes it as `--cluster-id`:

```bash
playground cluster-link create --cluster europe --link source-initiated-link --config link.mode=DESTINATION --config connection.mode=INBOUND --source-cluster us
playground cluster-link create --cluster us --link source-initiated-link --config link.mode=SOURCE --config connection.mode=OUTBOUND --config bootstrap.servers=broker-europe:9092 --source-cluster europe
```

The mirror topic `demo` is created on europe, like any mirror topic. The script checks that the 20 records produced before the link and the 10 produced after are consumed from `demo` on europe, and that `broker-europe` still cannot reach `broker-us:9092` at the end: every connection of the link was opened by us. The block is removed when the script exits.

On secured clusters, the source half also needs the credentials of the link principal on its own cluster (`local.security.protocol`, `local.sasl.mechanism`, `local.sasl.jaas.config`) and, with several listeners, `local.listener.name`. Cluster link settings such as consumer offset sync or auto-create mirror topics go on the destination half, not the source half.

## Use it in a repro

```bash
# links of a cluster, and wait for one to be ACTIVE
playground cluster-link list --cluster europe
playground cluster-link list --cluster europe --link demo-link --wait-for-state ACTIVE
playground cluster-link describe --cluster europe --link demo-link

# change a config of a running link (a value with a comma, such as consumer.offset.group.filters, goes in a --config-file)
playground cluster-link config get --cluster europe --link demo-link
playground cluster-link config set --cluster europe --link demo-link --config consumer.offset.sync.ms=3000

# mirror topics: state and lag, pause, promote (planned) or fail over (disaster)
playground cluster-link mirror describe --cluster europe --topic demo
playground cluster-link mirror pause --cluster europe --topic demo
playground cluster-link mirror promote --cluster europe --topic demo
playground cluster-link mirror failover --cluster europe --topic demo
```

The consumers of `start-plaintext.sh` and `start-plaintext-automatic-topic-creation.sh` still run `kafka-console-consumer` with `group.id=my-consumer-group`: the consumer offset sync needs a group that commits its offsets, which `playground topic consume` does not do.

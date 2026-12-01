# Consumer rebalance protocol (KIP-848) versus the classic protocol

## Objective

Quickly compare the two rebalance protocols of the Java consumer on the same topic: the classic protocol
(`group.protocol=classic`) and the consumer rebalance protocol of [KIP-848](https://cwiki.apache.org/confluence/display/KAFKA/KIP-848%3A+The+Next+Generation+of+the+Consumer+Rebalance+Protocol)
(`group.protocol=consumer`), where the broker computes the assignment and members get their partitions
incrementally, without a stop-the-world rebalance of the whole group.

From the [Confluent docs](https://docs.confluent.io/platform/current/clients/consumer.html):

* "The partition.assignment.strategy parameter is not supported when the consumer rebalance protocol, group.protocol=consumer, is enabled."
* "With the classic protocol, the coordinator validates the member ID and generation. With the consumer group protocol (group.protocol=consumer), the coordinator validates the member epoch."
* [Upgrade notes](https://docs.confluent.io/platform/current/installation/upgrade.html): "The Classic consumer rebalance protocol remains the default and is fully supported in Confluent Platform 8.4. As advance notice, KIP-1274 plans to change the KafkaConsumer default to group.protocol=consumer in Confluent Platform 9.0 and to remove the Classic protocol from KafkaConsumer in Confluent Platform 10.0."
* [Deprecations](https://docs.confluent.io/platform/current/deprecations.html): from CP 8.3, "When a consumer uses the classic protocol, the client logs an informational message that recommends the Consumer protocol".

## Requirements

* CP 8.0 or later (the script exits with code 111, skipped, on an older version), plaintext environment

## How to run

```bash
playground run -f consumer-rebalance-protocol<tab>
```

## What the script does

1. topic `orders` (6 partitions, 600 records); group `orders-classic` with 2 members started with `playground consumer-group consume --group-protocol classic &`, group `orders-consumer` with 2 members started with `--group-protocol consumer &`, and `playground consumer-group describe --wait-for-members 2` for each
2. `playground consumer-group list --type`: checks that `orders-classic` is of type classic and `orders-consumer` of type consumer; `describe --state` of both

   ```text
   GROUP                                              TYPE
   orders-classic                                     Classic
   orders-consumer                                    Consumer
   ```

   The broker logs each member of the consumer group: `[GroupId orders-consumer] Member 0RNukHuHRyWsVclAtpDhZQ joins the consumer group using the consumer protocol.`
3. a third member joins each group, and the script checks the coordinator log lines of the broker: the classic group goes through `PreparingRebalance` and a new generation of the whole group at each join, the consumer group only bumps its group epoch and the broker computes the target assignment (never `PreparingRebalance`):

   ```text
   INFO [GroupCoordinator id=1 topic=__consumer_offsets partition=20] Preparing to rebalance group orders-classic in state PreparingRebalance with old generation 2 (reason: Adding new member …)
   INFO [GroupCoordinator id=1 topic=__consumer_offsets partition=20] Stabilized group orders-classic generation 3 with 3 members.
   INFO [GroupCoordinator id=1 topic=__consumer_offsets partition=40] [GroupId orders-consumer] Bumped group epoch to 4 with metadata hash 4485735473039468970.
   INFO [GroupCoordinator id=1 topic=__consumer_offsets partition=40] [GroupId orders-consumer] Computed a new target assignment for epoch 4 with 'uniform' assignor in 0ms.
   ```
4. checks that each group consumed the 600 different records (around a rebalance a record can come twice, none is missing)
5. a member with `group.protocol=consumer` and `partition.assignment.strategy`: checks it is refused

   ```text
   org.apache.kafka.common.config.ConfigException: partition.assignment.strategy cannot be set when group.protocol=CONSUMER
   ```

## Kafka Streams

Kafka Streams has its own broker-driven protocol, the [Streams Rebalance Protocol](https://docs.confluent.io/platform/current/streams/developer-guide/streams-rebalance-protocol.html)
(KIP-1071, `group.protocol=streams` in the Kafka Streams application). From the docs: "Starting with Kafka 4.2, the
Streams Rebalance Protocol is enabled by default on new clusters. Both brokers and clients must be running Kafka 4.2 or
later to use this protocol." (CP 8.2 or later; existing clusters: `kafka-features upgrade --feature streams.version=1`,
broker side `group.coordinator.rebalance.protocols` includes `streams`). The docs list what is not included in this
release: topology updates, the high availability assignor (sticky assignor only, no warmup tasks), regular expression
subscriptions, and online migration (only offline: all instances stopped, the group empty). This example does not run a
Kafka Streams application: see [other/kafka-streams](../kafka-streams/) for the rebalances of a Streams application with
the classic protocol (`playground streams status`).

## Use it in a repro

```bash
# a member of a group with each protocol (in the background)
playground consumer-group consume --topic <topic> --group <group> --group-protocol consumer --consumer-property client.id=member-1 --timeout 300 &
playground consumer-group consume --topic <topic> --group <group2> --group-protocol classic --timeout 300 &

# the type of the groups, their members (epochs and target assignment of a consumer group) and their state
playground consumer-group list --type
playground consumer-group describe --group <group> --wait-for-members 2
playground consumer-group describe --group <group> --state
```

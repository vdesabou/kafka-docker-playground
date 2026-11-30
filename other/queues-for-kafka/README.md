# Queues for Kafka (share groups, KIP-932)

## Objective

Quickly test [Queues for Kafka](https://docs.confluent.io/platform/current/clients/share-consumers.html): share groups and share consumers ([KIP-932](https://cwiki.apache.org/confluence/display/KAFKA/KIP-932%3A+Queues+for+Kafka)), with the [dead-letter queue for share groups](https://docs.confluent.io/platform/current/clients/share-consumers.html#configure-dead-letter-queues-for-share-groups) ([KIP-1191](https://cwiki.apache.org/confluence/display/KAFKA/KIP-1191%3A+Dead-letter+queues+for+share+groups)).

Unlike a consumer group, where a partition is assigned to one consumer only, the consumers of a share group read the same partitions together: each record is acquired by one consumer at a time, under a lock, and acknowledged one by one (accept, release or reject). The number of consumers is not limited by the number of partitions.

The example uses the [`playground share-group`](https://kafka-docker-playground.io/#/playground%20share-group) commands, which wrap the tools of the broker image (`kafka-console-share-consumer`, `kafka-share-groups`, `kafka-configs --entity-type groups`, `kafka-features`), so no client has to be built.

## Requirements

* CP 8.2 or later (the script exits with code 111, skipped, on an older version). Share groups are enabled by default from CP 8.4. On CP 8.2 and 8.3 the script enables them with `playground share-group enable` (`share.version=1`)
* Dead-letter queues need CP 8.4 and `share.version=2` (`playground share-group enable --dlq`): on CP 8.2 and 8.3, step 4 is skipped and the records are only archived
* The plaintext environment only: the override `docker-compose.plaintext.yml` sets the replication factor of the share coordinator state topic (`__share_group_state`, 3 by default) to 1 for the single broker:

```yaml
KAFKA_SHARE_COORDINATOR_STATE_TOPIC_REPLICATION_FACTOR: 1
KAFKA_SHARE_COORDINATOR_STATE_TOPIC_MIN_ISR: 1
```

## How to run

```bash
playground run -f queues-for-kafka<tab>
```

## What the script does

1. Creates topic `orders` with **1 partition**. It sets `share.auto.offset.reset=earliest` on share group `orders-workers` (a share group starts at the latest offset by default) with `playground share-group config set`. Then it starts 3 share consumers in the background (`playground share-group consume --consumer-property share.acquire.mode=record_limit --consumer-property max.poll.records=1 &`), waits for them with `playground share-group describe --wait-for-members 3`, and produces 30 records. It checks that the 30 records were processed exactly once, by at least 2 consumers, from the single partition. With a consumer group, only one of the 3 consumers would get records
2. `playground share-group list` and `describe`: lag 0
3. Creates topic `payments`, with `share.delivery.count.limit=3` on group `payments-workers` (and, from CP 8.4, the dead-letter queue topic `dlq.payments` with `errors.deadletterqueue.group.enable=true` and the group configs `errors.deadletterqueue.topic.name=dlq.payments` and `errors.deadletterqueue.copy.record.enable=true`). It produces 5 records. A share consumer started with `--release` gives back every record it gets: each record is delivered 3 times (`Delivery:1`, `2`, `3`), so 15 deliveries, then the broker stops delivering it
4. From CP 8.4, it consumes the 5 records from `dlq.payments`, with their `__dlq.errors.*` headers:

```text
Headers:__dlq.errors.topic:payments,__dlq.errors.partition:0,__dlq.errors.offset:0,__dlq.errors.group:payments-workers,__dlq.errors.delivery.count:3,__dlq.errors.message:Offset delivery count exceeded the threshold.|Key:null|Value:payment-1
```

A record rejected by the consumer (`playground share-group consume --reject`, `AcknowledgeType.REJECT` in the Java client) goes to the dead-letter queue right away, without waiting for the delivery count limit.

⚠️ The assignor of a share group can leave a member without any partition: in step 1, one of the 3 consumers often gets no record (`#PARTITIONS 0` in `playground share-group describe --members`).

## Use it in a repro

```bash
# share groups, their members, start offset and lag
playground share-group list
playground share-group describe --group <group> --members

# group configs (share.auto.offset.reset, share.record.lock.duration.ms, share.delivery.count.limit, errors.deadletterqueue.topic.name…)
playground share-group config get --group <group>
playground share-group config set --group <group> --config share.auto.offset.reset=earliest

# a share consumer that fails to process the records
playground share-group consume --topic <topic> --group <group> --release

# start the group again from the beginning (the group must have no active member)
playground share-group reset-offsets --group <group> --topic <topic> --to-earliest
```

# Multi-Region Clusters (observers, replica placement, automatic observer promotion)

## Objective

Quickly test [Multi-Region Clusters](https://docs.confluent.io/platform/current/multi-dc-deployments/multi-region.html) (MRC) of Confluent Server: [replica placement](https://docs.confluent.io/platform/current/multi-dc-deployments/multi-region.html#replica-placement) with synchronous replicas in one region and observers (asynchronous replicas) in another, [automatic observer promotion](https://docs.confluent.io/platform/current/multi-dc-deployments/multi-region.html#automatic-observer-promotion) (`observerPromotionPolicy`), and the manual failover to the observers when a whole region goes down.

A base for support repros about MRC: a partition below `min.insync.replicas`, an observer that does (or does not) join the ISR, `NOT_ENOUGH_REPLICAS`, an unclean leader election to fail over to the other region.

## Requirements

CP 6.1 or later: automatic observer promotion (`observerPromotionPolicy`) needs the replica placement version 2 (the script exits with code 111, skipped, before).

## Topology

The plaintext environment with 3 brokers (`ENABLE_KAFKA_NODES`, like `playground run --enable-multiple-brokers`), with a `broker.rack` each (`docker-compose.plaintext.yml`):

| Region (`broker.rack`) | Brokers | Role in the topics |
| --- | --- | --- |
| `west` | 1, 2 | the 2 synchronous replicas |
| `east` | 3 | the observer |

The KRaft controller plays the role of the third site that keeps the quorum when a region is lost. `replica.selector.class=org.apache.kafka.common.replica.RackAwareReplicaSelector` is set too, so a consumer with `client.rack=east` reads from the observer of its region ([follower fetching](https://docs.confluent.io/platform/current/multi-dc-deployments/multi-region.html#fetch-from-follower)).

Two topics with the same placement, `min.insync.replicas=2`, and a different `observerPromotionPolicy`:

```json
{
  "version": 2,
  "replicas": [ { "count": 2, "constraints": { "rack": "west" } } ],
  "observers": [ { "count": 1, "constraints": { "rack": "east" } } ],
  "observerPromotionPolicy": "under-min-isr"
}
```

* `orders`: `under-min-isr` (`placement-orders.json`), the default of version 2: the observer joins the ISR when the ISR is below `min.insync.replicas`
* `payments`: `leader-is-observer` (`placement-payments.json`), always the behaviour of version 1: the observer joins the ISR only after an unclean leader election made it leader

They are created with `playground topic create --replica-placement <file>`, which sets the topic config `confluent.placement.constraints`.

## How to run

```bash
playground run -f multi-region-clusters<tab>
```

## What the script does

1. `playground broker describe` shows the racks (`west`, `west`, `east`), and `playground broker health --wait-healthy`
2. creates `orders` and `payments`: `Replicas: 2,1,3	Isr: 2,1	Observers: 3`, and produces 100 records to each:

   ```text
   Topic: orders	Partition: 0	Leader: 2	Replicas: 2,1,3	Isr: 2,1	Offline: 	Observers: 3	Elr: 	LastKnownElr:
   ```

3. kills the follower of west (`playground broker stop --kill`): the ISR (1 broker) is below `min.insync.replicas=2`
   * `orders` (`under-min-isr`): the observer is promoted into the ISR automatically, and 100 more records are produced with acks=all

     ```text
     Topic: orders	Partition: 0	Leader: 2	Replicas: 2,1,3	Isr: 2,3	Offline: 1	Observers: 3	Elr: 	LastKnownElr:
     ```

   * `payments` (`leader-is-observer`): the observer stays out of the ISR (the stopped broker is an eligible leader replica, `Elr`, KIP-966), and an acks=all producer fails:

     ```text
     Topic: payments	Partition: 0	Leader: 2	Replicas: 1,2,3	Isr: 2	Offline: 1	Observers: 3	Elr: 1	LastKnownElr:
     org.apache.kafka.common.errors.NotEnoughReplicasException: Messages are rejected since there are fewer in-sync replicas than required.
     ```

4. starts the broker again: once caught up, it rejoins the ISR and the observer of `orders` is demoted (`Isr: 1,2`)
5. kills both brokers of west, like the loss of the region. The observer was not in the ISR at that moment, so even `under-min-isr` cannot promote it: both topics are offline

   ```text
   Topic: orders	Partition: 0	Leader: none	Replicas: 2,1,3	Isr: 	Offline: 1,2	Observers: 3	Elr: 1,2	LastKnownElr: 2
   ```

   The manual failover to east is an unclean leader election (`playground topic elect-leader --unclean`): the observer becomes the leader (`Leader: 3	Isr: 3`). With 1 replica in the ISR, below `min.insync.replicas=2`, the script produces 10 records with `acks=1`. ⚠️ An unclean election loses the records that the observer had not replicated yet (observers are asynchronous): here it was caught up, nothing is lost
6. starts the 2 brokers of west: they rejoin the ISR, the leadership goes back to west and the observer is demoted (`Leader: 2	Isr: 1,2`). The 210 records are all there (`playground topic consume --min-expected-messages 210`)

## Use it in a repro

```bash
# racks of the brokers
playground broker describe

# a topic with a replica placement (Leader, Replicas, Isr, Observers of each partition)
playground topic create --topic <topic> --replica-placement placement.json --config min.insync.replicas=2
playground topic describe --topic <topic>

# lose a broker, or a region
playground broker stop --broker 2 --kill
playground broker start --broker 2

# fail over to the observers
playground topic elect-leader --topic <topic> --unclean
```

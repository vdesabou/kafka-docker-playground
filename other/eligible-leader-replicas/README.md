# Eligible Leader Replicas (KIP-966)

## Objective

Quickly test [Eligible Leader Replicas](https://kafka.apache.org/43/operations/eligible-leader-replicas/) (ELR, [KIP-966](https://cwiki.apache.org/confluence/display/KAFKA/KIP-966%3A+Eligible+Leader+Replicas) part 1): which replicas can become leader when the last member of the ISR is gone, the `Elr` and `LastKnownElr` fields of `kafka-topics --describe`, what a crash (unclean shutdown) changes, and the same failures without ELR.

From the Apache Kafka docs:

> As the "strict min ISR" rule has been generally applied, which means the high watermark for the data partition can't advance if the size of the ISR is smaller than the min ISR (min.insync.replicas), it makes some replicas that are not in the ISR safe to become the leader. The KRaft controller stores such replicas in the PartitionRecord field called Eligible Leader Replicas. During the leader election, the controller will select the leaders with the following order:
>
> 1. If ISR is not empty, select one of them.
> 2. If ELR is not empty, select one that is not fenced.
> 3. Select the last known leader if it is unfenced. This is a similar behavior prior to the 4.0 when all the replicas are offline.

## Requirements

* **CP 8.0 or later** (the script exits with code 111, skipped, before): "Starting from Apache Kafka 4.0, Eligible Leader Replicas (KIP-966 Part 1) is available for the users to an improvement to Kafka replication (ELR is enabled by default on new clusters starting 4.1)" ([Apache Kafka docs](https://kafka.apache.org/43/operations/eligible-leader-replicas/)), and "Confluent Platform 8.0 (based on Kafka 4.0)" ([Supported Versions and Interoperability](https://docs.confluent.io/platform/current/installation/versions-interoperability.html)). ELR is a feature of the KRaft controller: CP 8.0 has no ZooKeeper mode. On CP 8.0, where ELR is not enabled by default, the script finalizes `eligible.leader.replicas.version=1` itself
* the plaintext environment with 3 brokers (`ENABLE_KAFKA_NODES`, like `playground run --enable-multiple-brokers`). The topics have a replication factor of 2, so the third broker stays up when both replicas are down and answers `playground topic describe`

## How to run

```bash
playground run -f eligible-leader-replicas<tab>
```

## What the script does

1. checks the feature level with `playground broker feature get` (`eligible.leader.replicas.version  1  0 to 1` on CP 8.4.1)
2. creates topic `orders`, replication factor 2, `min.insync.replicas=2`, and produces 100 records
3. **with ELR, clean shutdowns** (`playground broker stop`, controlled shutdown). The follower stops: the ISR (1) is below `min.insync.replicas`, the follower goes to the ELR. Then the leader stops: no leader, both replicas are in the ELR, `LastKnownElr` is the last leader:

   ```text
   Topic: orders	Partition: 0	Leader: 1	Replicas: 1,2	Isr: 1	Offline: 2	Elr: 2	LastKnownElr:
   Topic: orders	Partition: 0	Leader: none	Replicas: 1,2	Isr: 	Offline: 1,2	Elr: 1,2	LastKnownElr: 1
   ```

4. the follower comes back: the controller elects it from the ELR (no unclean election, the 100 records are there). `kafka.controller:type=ControllerStats,name=ElectionFromEligibleLeaderReplicasPerSec` of the controller shows `Count = 1`:

   ```text
   Topic: orders	Partition: 0	Leader: 2	Replicas: 1,2	Isr: 2	Offline: 1	Elr: 1	LastKnownElr:
   ```

5. **with ELR, crashes** (`playground broker stop --kill`, unclean shutdown), on topic `shipments`. Same `Elr: 1,3  LastKnownElr: 3` once both are down. But the follower that comes back after an unclean shutdown is removed from the ELR (it may have lost records that were not flushed) and is not elected: the partition waits for its last known leader:

   ```text
   Topic: shipments	Partition: 0	Leader: none	Replicas: 3,1	Isr: 	Offline: 1,3	Elr: 1,3	LastKnownElr: 3
   Topic: shipments	Partition: 0	Leader: none	Replicas: 3,1	Isr: 	Offline: 3	Elr: 3	LastKnownElr: 3
   Topic: shipments	Partition: 0	Leader: 3	Replicas: 3,1	Isr: 1,3	Offline: 	Elr: 	LastKnownElr:
   ```

6. **without ELR** (`playground broker feature downgrade --feature eligible.leader.replicas.version=0`, "Downgrades are safe to perform by setting eligible.leader.replicas.version=0"), clean shutdowns on topic `payments`: the last leader stays in the ISR, nothing is in the ELR, and the follower that comes back cannot be elected. The partition stays offline until the last leader is back:

   ```text
   Topic: payments	Partition: 0	Leader: none	Replicas: 3,1	Isr: 3	Offline: 1,3	Elr: 	LastKnownElr:
   ```

   then `eligible.leader.replicas.version=1` again.

⚠️ From the docs, when ELR is enabled, `min.insync.replicas` changes meaning and is managed at the cluster level: "If min.insync.replicas is updated for a topic, the ELR state will be cleaned", "The alteration of min.insync.replicas config at the broker-level is not allowed".

## Two-phase commit transactions (KIP-939)

Not covered here. The CP 8.4 configuration references document `transaction.two.phase.commit.enable` on the broker ("Allow participation in Two-Phase Commit (2PC) transactions with an external transaction coordinator") and on the producer ("If set to true, then the broker is informed that the client is participating in two phase commit protocol and transactions that this client starts never expire"). Showing it needs a Java application that prepares the transaction and lets an external coordinator commit it: the console tools of the image cannot.

## Use it in a repro

```bash
# feature levels, enable or disable ELR
playground broker feature get --feature eligible.leader.replicas.version
playground broker feature downgrade --feature eligible.leader.replicas.version=0
playground broker feature upgrade --feature eligible.leader.replicas.version=1

# Leader, Isr, Elr, LastKnownElr of each partition
playground topic describe --topic <topic>

# a clean shutdown (stays in the ELR) or a crash (removed from the ELR when it comes back)
playground broker stop --broker 2
playground broker stop --broker 2 --kill
playground broker start --broker 2
```

# Broker health, failures, rolling restart and transactions

## Objective

Showcase the [`playground broker`](https://kafka-docker-playground.io/#/playground%20broker) commands on 3 brokers: check the health of the cluster, crash and restart a broker, restart all the brokers like a rolling upgrade, read the broker metrics, and find and abort an open transaction that blocks `read_committed` consumers, by its start offset (`abort`) or by its transactional id (`force-terminate`, KIP-939).

🍪 Deep dive: [brokers and transactions](https://kafka-docker-playground.io/#/deep-dive-broker)

## How to run

```bash
playground run -f broker-health-and-transactions<tab>
```

## What the script does

It starts the plaintext environment with 3 brokers (ids 1, 2 and 3, like `--enable-multiple-brokers`), then:

1. describes the cluster (brokers, active controller, feature levels) and checks its health: `broker describe`, `broker health --wait-healthy`
2. creates topic `orders` (3 partitions, replication factor 3, `min.insync.replicas=2`), produces 100 records and displays the key JMX metrics of each broker: `broker metrics --topic orders`
3. kills broker 3, like a crash: `broker stop --broker 3 --kill`. `broker health` exits with 1 and reports broker 3 as down
4. produces 100 more records: acks=all still works with 2 in-sync replicas out of 3
5. starts broker 3 again and waits for the cluster to be healthy: `broker start --broker 3`
6. restarts the 3 brokers one at a time, waiting for a healthy cluster in between: `broker rolling-restart`. The 200 records are still there
7. produces 10 records to topic `payments` in a transaction left open: `topic produce --transactional-id payments-txn --transaction open --transaction-timeout 900000`, then `broker transactions list --state Ongoing`, `describe --transactional-id payments-txn`, `describe-producers --topic payments` (⚠️ on the start offset of the open transaction)
8. produces 5 records without transaction: `topic consume --isolation-level read_committed --count` stays at 0 (read_uncommitted counts them all), because the open transaction holds the last stable offset (LSO)
9. checks that the transaction is not hanging (its coordinator still tracks it, it would be aborted after `transaction.timeout.ms`, 15 minutes here) with `broker transactions find-hanging`, and aborts it anyway: `broker transactions abort --topic payments --partition 0 --start-offset <offset>`. The LSO moves, read_committed now counts the 5 records (the aborted ones are skipped)
10. consumes the 5 records with `--isolation-level read_committed`
11. (CP 8.0 or later) leaves a second transaction of `payments-txn` open, produces 5 more records (read_committed still counts 5), then ends it by its transactional id: `broker transactions force-terminate --transactional-id payments-txn` (`kafka-transactions force-terminate`, KIP-939). The coordinator aborts it and bumps the producer epoch, which fences the producer that opened it:

    ```text
    💣 Force terminating the ongoing transaction of payments-txn (Ongoing)
    ✅ transaction of payments-txn force terminated: aborted, and its producer fenced (epoch bumped)
    ```

12. consumes the 10 records produced outside the transactions with `--isolation-level read_committed`

`force-terminate` only needs the transactional id, but the coordinator must still track the transaction (`Ongoing`): a hanging transaction (`find-hanging`) needs `abort`. The raw `kafka-transactions force-terminate` creates a transactional id it does not know; `playground broker transactions force-terminate` checks it exists first.

KIP-939 is meant for two-phase commit transactions (`transaction.two.phase.commit.enable=true` on the brokers, a static config, and on the producer), which never time out. In CP 8.4.1, the Java producer accepts `transaction.two.phase.commit.enable=true` but does not send it to the coordinator (its `InitProducerId` request only carries `transactionTimeoutMs`), so its transactions still expire after `transaction.timeout.ms`, with or without the broker config:

```text
INFO [TransactionCoordinator id=1] Completed rollback of ongoing transaction for transactionalId payments-2pc due to timeout (kafka.coordinator.transaction.TransactionCoordinator)
```

## Use it in a repro

While a connector or a client runs:

```bash
# a broker goes away (controlled shutdown, or a crash with --kill), then comes back
playground broker stop --broker 2
playground broker health
playground broker start --broker 2

# a rolling upgrade of the brokers
playground broker rolling-restart

# records in a transaction that never ends (aborted by the coordinator after --transaction-timeout)
playground topic produce -t <topic> --nb-messages 10 --value 'x-%g' --transactional-id my-txn --transaction open --transaction-timeout 900000

# the lag of a read_committed sink is stuck: is a transaction open?
playground broker transactions describe-producers --topic <topic>
playground broker transactions find-hanging --topic <topic>

# end the open transaction of a transactional id (the coordinator still tracks it)
playground broker transactions force-terminate --transactional-id <id>
```

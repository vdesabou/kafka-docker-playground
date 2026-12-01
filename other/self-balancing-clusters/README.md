# Self-Balancing Clusters (remove a broker, add it back)

## Objective

Quickly test [Self-Balancing Clusters](https://docs.confluent.io/platform/current/clusters/sbc/index.html) of Confluent Server on Docker: a broker removed with `kafka-remove-brokers` (Self-Balancing moves its replicas to the other brokers, then shuts it down), and the same broker back, empty, filled again by Self-Balancing (trigger `EMPTY_BROKER`, the default: Self-Balancing moves replicas only when a broker is added or removed). It follows the [tutorial of the docs](https://docs.confluent.io/platform/current/clusters/sbc/sbc-tutorial.html), with the [`playground broker balancer`](https://kafka-docker-playground.io/#/playground%20broker) and `playground broker remove` commands.

The CFK version, where Self-Balancing is enabled by CFK, is in [`other/cfk-day2`](../cfk-day2) (`cfk-scale-out-brokers.sh`). The legacy Auto Data Balancer (`confluent-rebalancer`, Self-Balancing off) is in [`other/auto-data-balancer`](../auto-data-balancer).

## Requirements

CP 8.0 or later (the script exits with code 111, skipped, before), and one of the environments `plaintext` (default),
`sasl-plain`, `sasl-scram`, `sasl-ssl` or `2way-ssl` (`self-balancing-clusters-<environment>.sh`, or `PLAYGROUND_ENVIRONMENT=<environment>` with `self-balancing-clusters.sh`).
The balancer runs on the KRaft controller and connects to the brokers through their inter-broker listener: in the
secured environments, `environment/<env>/docker-compose-kraft.yml` gives the controllers its protocol and credentials
(SASL user `broker`, the client keystore and truststore). The docs (KRaft Configuration for Confluent Platform):
"controllers do not listen at the inter.broker.listener.name value, but this property defines a listener that the
brokers create, and controllers must specify in their security protocol and configuration so it can communicate with
the brokers". The other environments (kerberos, ldap, rbac, ssl_kerberos, sasl-oauthbearer…) are not covered: the
script exits with code 111 there.

⚠️ A race on `sasl-scram`: `start.sh` creates the SCRAM user `broker` (the inter-broker credential) after the startup,
so the balancer of the controller can initialize before any broker is in the metadata. It then fails once, never
retries, and stays `STARTING`:

```text
ERROR Uncaught exception in SBK_DataBalanceEngine-0:  (io.confluent.databalancer.ConfluentDataBalanceEngine)
java.lang.IllegalArgumentException: Bootstrap server endpoint was not provided in engine initialization context and could not be found with a listener name ListenerName(SASL_PLAINTEXT) from the broker metadata
```

On `sasl-scram`, when the balancer is not `ENABLED` 60 seconds after the brokers are healthy, the script restarts the
controller (`playground container restart -c controller`) and waits again. A real fix would create the SCRAM
credentials when the storage is formatted, before the brokers start (out of scope here).

Note: `connect/connect-datagen-source` also fails on `2way-ssl` on master (pre-existing, unrelated to the controller
settings of this environment).

| What | Documented minimum | Source |
| --- | --- | --- |
| Self-Balancing Clusters | CP 6.0: "Starting with Confluent Platform 6.0.0, you can use Self-Balancing Clusters to automatically manage the distribution of data across partitions" | [Best Practices for Kafka Production Deployments](https://docs.confluent.io/platform/current/kafka/post-deployment.html) |
| Self-Balancing with KRaft, removing and adding a broker (`kafka-remove-brokers`, the tutorial this example follows) | CP 7.9.0: "Prerequisites […] Confluent Platform 7.9.0 or later" | [Tutorial: Add and Remove Brokers with Self-Balancing](https://docs.confluent.io/platform/current/clusters/sbc/sbc-tutorial.html) |
| A KRaft controller (`docker-compose.plaintext.yml` changes the `controller` service) | CP 8.0 in the playground: "As of Confluent Platform 8.0, ZooKeeper is no longer available." Before CP 8.0, the playground starts ZooKeeper unless `ENABLE_KRAFT` is set | same tutorial |

## Configuration

The plaintext environment with 3 brokers (`ENABLE_KAFKA_NODES`, like `playground run --enable-multiple-brokers`), and `docker-compose.plaintext.yml`:

* on the 3 brokers **and on the controller** (KRaft): `confluent.balancer.enable=true`, `confluent.balancer.heal.uneven.load.trigger=EMPTY_BROKER`, `confluent.balancer.throttle.bytes.per.second=104857600`. Self-Balancing reads its metrics from the telemetry reporter, added by `confluent.reporters.telemetry.auto.enable` (true by default)
* nothing about the listener of the controller: the balancer runs on the controller and connects to the brokers through `inter.broker.listener.name`, which the KRaft controllers of the playground set to `BROKER` (`environment/plaintext/docker-compose-kraft.yml`). With a listener the brokers don't have (`PLAINTEXT`, before), the balancer stays `STARTING`, and the controller logs

  ```text
  ERROR Uncaught exception in SBK_DataBalanceEngine-0:  (io.confluent.databalancer.ConfluentDataBalanceEngine)
  java.lang.IllegalArgumentException: Bootstrap server endpoint was not provided in engine initialization context and could not be found with a listener name ListenerName(PLAINTEXT) from the broker metadata
  ```
* the internal topics with 2 replicas instead of 3 (`PLAYGROUND_INTERNAL_TOPICS_REPLICATION_FACTOR_OVERRIDE=2`, and `SCHEMA_REGISTRY_KAFKASTORE_TOPIC_REPLICATION_FACTOR=2` for `_schemas`): a topic with 3 replicas can't fit on 2 brokers, and Self-Balancing would refuse to remove a broker. The docs: replication factor greater than 1 and less than the number of brokers

## How to run

```bash
playground run -f self-balancing-clusters<tab>              # plaintext (or the environment in PLAYGROUND_ENVIRONMENT)
playground run -f self-balancing-clusters-sasl-plain<tab>   # the same scenario on sasl-plain
playground run -f self-balancing-clusters-sasl-scram<tab>   # sasl-scram
playground run -f self-balancing-clusters-sasl-ssl<tab>     # sasl-ssl
playground run -f self-balancing-clusters-2way-ssl<tab>     # 2way-ssl
```

The scenario is in `self-balancing-clusters.bash`, sourced by each script: CI only passes `--environment` to the
`connect/` examples, so each secured environment has its own script, run by the plaintext job of CI.

## What the script does

1. 3 brokers, `playground broker balancer status --wait-for-status ENABLED`: `Balancer status: ENABLED` within a minute of the start
2. topic `orders` (6 partitions, 2 replicas over the 3 brokers), 3000 records of 1 KB
3. `playground broker remove --broker 3 --no-wait`: Self-Balancing accepts the removal (`Started remove broker task for brokers [3].`), `playground broker remove --broker 3 --status` shows it in progress (`Broker 3 removal status - IN_PROGRESS.`), and the controller logs why nothing moves yet:

   ```text
   INFO Insufficient metric windows to compute compute initial removal plan (validation) for brokers 3, will attempt retry (com.linkedin.kafka.cruisecontrol.plan.PlanComputationUtils)
   INFO Will be retrying operation compute initial removal plan (validation) for brokers 3 in 90000 ms (io.confluent.databalancer.utils.OperationRetryer)
   ```

### Why the full scenario is optional

Self-Balancing computes a removal or an addition plan only once it has enough metric windows: the controller logs `requiredNumWindows=6` and windows of 3 minutes (`MetricsWindow{sizeMs=180000}`), so about 18 minutes of samples after the balancer starts. The docs say it this way: "Wait 30 minutes after starting all components before removing brokers. Self-Balancing Clusters needs this time to initialize and collect metrics. Attempting broker removal too early results in an error due to insufficient metrics." ([tutorial](https://docs.confluent.io/platform/current/clusters/sbc/sbc-tutorial.html)). The window settings are not among the documented `confluent.balancer.*` configs. The moves themselves are short (25 MB here).

With `SBC_FULL_SCENARIO=true` (about 45 minutes), the script goes on:

4. waits for the end of the removal of broker 3: its replicas move to brokers 1 and 2, then it shuts down (21 minutes in a run, nearly all of it waiting for the metric windows):

   ```text
   Broker 3 removal status - SUCCESS. Sub-task statuses:
     Partition Reassignment: COMPLETED
     Broker Shutdown: COMPLETED
   ✅ broker 3 has no replica of orders anymore (it had 4)
   ```

5. broker 3 comes back (its container restarts on its own, `restart: always`), empty: Self-Balancing fills it (trigger `EMPTY_BROKER`), after another wait for metric windows (`Insufficient metric windows to compute compute add broker plan for brokers 3`, then `Computed plan for broker addition operation … 113 inter-broker replica moves moving (25 MB) of data`, 20 minutes in a run):

   ```text
   ✅ Self-Balancing moved replicas of 1 partition(s) of orders to broker 3
   Topic: orders	Partition: 3	Leader: 3	Replicas: 3,2	Isr: 2,3
   ```

```bash
SBC_FULL_SCENARIO=true playground run -f self-balancing-clusters<tab>
```

## Use it in a repro

```bash
# the balancer, and the uneven load balance status
playground broker balancer status
playground broker balancer status --wait-for-status ENABLED --max-wait 900

# remove a broker (retried while Self-Balancing has not collected enough metrics), then follow it
playground broker remove --broker 3
playground broker remove --broker 3 --status

# where the replicas are
playground topic describe --topic <topic>
```

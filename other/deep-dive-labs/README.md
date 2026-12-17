# Deep dive labs

## Objective

Each script replays the hands-on lab of one page of the [🍪 Deep dives](https://kafka-docker-playground.io/#/deep-dives)
and asserts the outputs the page quotes. CI runs them, so that a change of the `playground` CLI that makes a page wrong
shows up as a failing test: fix the CLI, or update the page and its lab together.

| Script | Page |
| --- | --- |
| `connector-smt-test.sh` | [Test a transform chain on a record](https://kafka-docker-playground.io/#/deep-dive-connector-smt-test) |
| `reproduction-models.sh` | [Reproduction models: bootstrap, check, export, import](https://kafka-docker-playground.io/#/deep-dive-reproduction-models) (needs the private `reproduction-models` submodule, exits 111 without it) |
| `container-lifecycle.sh` | [Containers: exec, cp, restart vs recreate, environment, JDK](https://kafka-docker-playground.io/#/deep-dive-container-lifecycle) |
| `connector-troubleshooting.sh` | [`connector diagnose` and the dead letter queue](https://kafka-docker-playground.io/#/deep-dive-connector-troubleshooting) |
| `container-logs.sh` | [`container logs`](https://kafka-docker-playground.io/#/deep-dive-container-logs) |
| `analyze-logs.sh` | [`analyze logs`](https://kafka-docker-playground.io/#/deep-dive-analyze-logs) (no container: the samples and small files written by the lab) |
| `offsets-and-lag.sh` | [offsets and lag](https://kafka-docker-playground.io/#/deep-dive-offsets-and-lag) |
| `log-levels.sh` | [log levels](https://kafka-docker-playground.io/#/deep-dive-log-levels) |
| `licensing.sh` | [Licenses of Connect workers and connectors](https://kafka-docker-playground.io/#/deep-dive-licensing) (3 brokers, CP 8.1+: exits 111 before) |
| `network-traffic.sh` | [A slow or broken network, on purpose](https://kafka-docker-playground.io/#/deep-dive-network-traffic) |
| `topic-produce.sh` | [Produce test data](https://kafka-docker-playground.io/#/deep-dive-topic-produce) |
| `topic-consume.sh` | [Read a topic](https://kafka-docker-playground.io/#/deep-dive-topic-consume) |
| `connector-create-or-update.sh` | [Deploy a connector](https://kafka-docker-playground.io/#/deep-dive-connector-create-or-update) |
| `connector-plugin.sh` | [Connector plugins](https://kafka-docker-playground.io/#/deep-dive-connector-plugin) |
| `schema.sh` | [Schema Registry](https://kafka-docker-playground.io/#/deep-dive-schema) |
| `jvm-diagnostics.sh` | [JVM diagnostics](https://kafka-docker-playground.io/#/deep-dive-jvm-diagnostics) |
| `run-and-versions.sh` | [Running examples and changing versions (update-version steps only)](https://kafka-docker-playground.io/#/deep-dive-run-and-versions) |
| `secured-environments.sh` | [Secured environments](https://kafka-docker-playground.io/#/deep-dive-secured-environments) (starts sasl-ssl then rbac-sasl-plain itself) |
| `replication.sh` | [Replication between clusters](https://kafka-docker-playground.io/#/deep-dive-replication) (starts mdc-plaintext itself, replays Replicator, MirrorMaker 2 and Cluster Linking) |
| `ansible.sh` | [cp-ansible](https://kafka-docker-playground.io/#/deep-dive-ansible) (starts the ansible environment itself, then a customer inventory with SASL_SSL, `ansible-customer-hosts.yml`) |
| `cfk.sh` | [Confluent for Kubernetes](https://kafka-docker-playground.io/#/deep-dive-cfk) (runs in the cfk CI job only, exits 111 with any other environment) |
| `fully-managed.sh` | [Fully managed connectors (Confluent Cloud)](https://kafka-docker-playground.io/#/deep-dive-fully-managed) — skipped without Confluent Cloud credentials |
| `topic-administration.sh` | [Topic administration](https://kafka-docker-playground.io/#/deep-dive-topic-administration) |
| `broker.sh` | [Brokers and transactions](https://kafka-docker-playground.io/#/deep-dive-broker) (3 brokers: a crash, a rolling restart, an open transaction) |
| `observability.sh` | [Observability](https://kafka-docker-playground.io/#/deep-dive-observability) (starts plaintext with `ENABLE_JMX_GRAFANA`, `ENABLE_CONTROL_CENTER` and `ENABLE_KSQLDB`: the metrics digests of the brokers, controller, workers, Schema Registry and ksqlDB, MBeans, Prometheus targets and names, Grafana, Pyroscope, Control Center's Prometheus) |
| `connector-benchmark.sh` | [`connector benchmark`](https://kafka-docker-playground.io/#/deep-dive-connector-benchmark) |
| `oracle-cdc.sh` | [Oracle CDC: LogMiner and XStream](https://kafka-docker-playground.io/#/deep-dive-oracle-cdc) (runs the Oracle XStream example itself, about 10 minutes; the LogMiner connector is not replayed) |
| `ksqldb.sh` | [ksqlDB](https://kafka-docker-playground.io/#/deep-dive-ksqldb) (starts plaintext with `ENABLE_KSQLDB` and the processing log, `docker-compose.plaintext.ksqldb.yml`) |
| `flink.sh` | [Flink SQL](https://kafka-docker-playground.io/#/deep-dive-flink) (starts plaintext with `ENABLE_FLINK` and the Kafka SQL connector jar) |
| `tcp-proxy.sh` | [TCP proxy (Zazkia)](https://kafka-docker-playground.io/#/deep-dive-tcp-proxy) (runs the JDBC PostgreSQL source example itself) |
| `java-debugging.sh` | [Debugging the JVM](https://kafka-docker-playground.io/#/deep-dive-java-debugging) (`testssl` and `generate-diagnostics` not replayed) |
| `ec2.sh` | [AWS EC2 instances](https://kafka-docker-playground.io/#/deep-dive-ec2) (read-only steps, skipped without AWS credentials; creates a billed instance only with `PLAYGROUND_LAB_EC2_CREATE=1`) |
| `academy.sh` | [Playground Academy](https://kafka-docker-playground.io/#/academy) (runs the reproduction models of the beginner and advanced exercises in `academy/`, the failure each one is about then the fix the page gives; the S3 exercise only with AWS credentials) |
| `academy-broker.sh` | [Playground Academy](https://kafka-docker-playground.io/#/academy), the broker exercises (`academy/environment-plaintext`: duplicate node id, cluster id mismatch, copied `advertised.listeners`, no controller majority, acks=all and min ISR, a client quota, a replication throttle left by Auto Data Balancer, a ZooKeeper to KRaft migration stopped at phase 3 on CP 7.9, a compacted topic that keeps its old versions in the active segment, records refused by `max.request.size` then `max.message.bytes`), each symptom then the fix the page gives; KRaft only (exit 111 below CP 8) |
| `academy-sink-offsets.sh` | [Playground Academy](https://kafka-docker-playground.io/#/academy), the sink offsets exercises (`academy/connect-connect-filestream-sink`: a new sink that skips the records already in the topic, a `read_committed` sink blocked by an open transaction, a sink stuck on the partitions of a broker the worker resolves to a stale address, a deleted topic recreated with one partition by the consumer of a running connector), each symptom then the fix the page gives |
| `academy-areas.sh` | [Playground Academy](https://kafka-docker-playground.io/#/academy), the 🌊 Streams, SR & Non-Java exercises (incompatible schema, empty ksqlDB table, a Python client without SASL on `sasl-plain`, a Kafka Streams application stopped by a poison pill, a Kafka Streams join of topics not co-partitioned, a pull query on a table not materialized, a sink converter with another subject naming strategy than the producer, late records of a Kafka Streams window), each symptom then the fix the page gives |
| `academy-security.sh` | [Playground Academy](https://kafka-docker-playground.io/#/academy), the 🔐 Platform, Security & Cloud Infra exercises (SASL password rotation on `sasl-plain`, TLS hostname verification and a worker whose clock is behind on `2way-ssl`, a connector service account without role bindings on `rbac-sasl-plain`, a rotated OAuth client secret on `sasl-oauthbearer`, a keytab out of date on `kerberos`, an exactly-once source without its transactional id ACL on `ldap-authorizer-sasl-plain`, a SCRAM user without a credential for the mechanism of the connector on `sasl-scram`, an Avro sink without its role binding on the subject on `rbac-sasl-plain`), each symptom then the fix the page gives |
| `academy-intermediate.sh` | [Playground Academy](https://kafka-docker-playground.io/#/academy), the other intermediate exercises (JDBC source modes, tasks and partitions, HTTP 400s, renamed sink); its own lab to stay well under the 60 minutes CI timeout of a script |
| `secrets.sh` | [Credentials and the 1Password setup](https://kafka-docker-playground.io/#/deep-dive-secrets) (no container, a throwaway store with the `file` backend; the 1Password steps are not replayed) |

The helpers shared by the scripts are in `lab-utils.bash` (`lab_run`, `lab_expect_contains`, `lab_expect_exit`…).
The labs need the plaintext environment (they exit 111 with another one), except `cfk.sh`, which needs `cfk`: in the cfk
CI job, `run-tests.sh` runs only that script of the folder.

## How to run

```bash
playground run -f other/deep-dive-labs/<script>.sh
```

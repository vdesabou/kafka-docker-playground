# 🌊 Streams, schemas and non-Java clients

For cases about **Schema Registry** (compatibility, subjects and ids, deletion, schema linking) and **data governance**
(data contracts, CSFLE and CSPE client-side encryption, Stream Catalog), **ksqlDB**, **Flink SQL** (local or Confluent Cloud), **Kafka Streams** and **non-Java clients** (.NET,
JavaScript, Python, Go, Rust, C/C++ librdkafka). Schema Registry comes with every environment, ksqlDB and Flink are one flag away.

> [!TIP]
> **🐳 A log bundle, with nothing installed but Docker.** `playground analyze logs` is also a public image: run it on
> the logs of the Kafka Streams instances or of a non-Java client attached to the case, from the folder that holds it, with no clone, no CLI and no environment.
> `--network none`: the logs never leave the machine.
> `docker run --rm --network none -v "$PWD":/data -e KDP_HOST_DIR="$PWD" ghcr.io/vdesabou/kdp-analyze-logs -f <bundle>.zip --sanitize`
> (to try it first: `cd /tmp && docker run --rm --network none -v "$PWD":/data -e KDP_HOST_DIR="$PWD" ghcr.io/vdesabou/kdp-analyze-logs --sample kafka_streams`).
> More: [🐳 With nothing installed but Docker](/deep-dive-analyze-logs.md?id=🐳-with-nothing-installed-but-docker).

## 🚀 5 commands to try

```bash
playground start-environment --environment plaintext       # broker, Schema Registry and Connect, no connector

playground schema check-compatibility --subject orders-value < new-order.avsc   # would the registry accept it? nothing registered
playground schema diff --subject orders-value --to @new-order.avsc              # the verdict of every compatibility rule at once
playground schema history --subject orders-value                                # who relaxed the rule, who deleted what, soft or permanent
playground schema describe --id 3                                               # the schema behind an id seen in a record
```

Every client example: `playground find-example --category client --limit 50`; schema examples: `playground find-example schema --category other`.

## ❓ Your question, the answer

| Question | Command or example |
| --- | --- |
| `Schema being registered is incompatible` | `schema set-compatibility` to the customer's rule, `schema register` their v1, then `schema check-compatibility` and `schema diff --to @<their v2>`: the verdict, its reasons and the field that breaks it |
| `Schema not found` / `Error retrieving Avro schema for id N` after a cleanup | `schema history -f <their _schemas dump>` shows the permanent delete and when; reproduce with `schema delete --subject <s> --permanent` (a soft delete doesn't reproduce it) |
| Which schema is this record using? | `topic consume -t <t> --last 1` for `ValueSchemaId:`, then `schema describe --id <id>` |
| The consumer reads the wrong subject | the subject name strategy of the producer: `schema list`, `topic consume --value-subject <s>` |
| Explicit topic-subject associations (CP 8.4+): native / shared schemas, `40904 An association already exists`, subject `:.<cluster id>:<topic>-value` | example [schema-registry/explicit-topic-subject-associations](https://github.com/vdesabou/kafka-docker-playground/tree/master/schema-registry/explicit-topic-subject-associations) (broker and controller settings, `kafka-topics --confluent-value-association <file>`) |
| Rebuild the customer's subjects locally, with their ids | `schema import -f <their /schemas dump, _schemas dump or export>`, `schema export` on the other side |
| A schema registered years ago is refused after an upgrade | `schema validate --cp-version <theirs> --cp-version <target> < schema.avsc` |
| Same schema in two registries or two contexts? Schema linking | `schema compare --from <source> --to <destination>`, `schema contexts`, `schema exporter`, example [multi-data-center/schema-linking](https://github.com/vdesabou/kafka-docker-playground/tree/master/multi-data-center/schema-linking) |
| Data contracts: `Rule failed: …`, records in the DLQ of a rule | `schema test-rules --record` with their records, `schema register --rule`, examples [schema-registry/data-contracts](https://github.com/vdesabou/kafka-docker-playground/tree/master/schema-registry/data-contracts), [other/data-contracts](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/data-contracts) |
| CSFLE (field level) and CSPE (payload) client-side encryption: a field or a record still encrypted after a connector or a consumer, `onFailure`, the KMS credentials of a connector | every example: `playground find-example --category governance`, and the [🔏 Data governance](/content?id=🔏-data-governance) section of the examples. Producer / consumer: [csfle-local-kms.sh](https://github.com/vdesabou/kafka-docker-playground/blob/master/schema-registry/data-contracts/csfle-local-kms.sh); connector (HTTP Sink, `csfle.enabled`, `value.converter.rule.executors._default_.param.*`): [http_csfle.sh](https://github.com/vdesabou/kafka-docker-playground/blob/master/connect/connect-csfle/http_csfle.sh), [http_cspe.sh](https://github.com/vdesabou/kafka-docker-playground/blob/master/connect/connect-csfle/http_cspe.sh); fully managed connector (HTTP Sink V2, `csfle.enabled`, `sr.service.account.id`, shared KEK in AWS KMS): [fully-managed-http-v2-sink-csfle-cspe.sh](https://github.com/vdesabou/kafka-docker-playground/blob/master/ccloud/fm-http-v2-sink/fully-managed-http-v2-sink-csfle-cspe.sh), and the fully managed HTTP Sink (v1), which does not support client-side encryption, fails with `User is denied operation Read on Kek … 40301`. ⚠️ The KMS client is cached per KEK url in the worker JVM: a connector without KMS credentials decrypts once another connector of the worker has |
| Stream Catalog: tags, business metadata | `topic tag`, `topic business-metadata`, example [ccloud/stream-catalog](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/stream-catalog) |
| Avro, JSON Schema, Protobuf, several event types in a topic | `other/schema-format-*`, [schema-registry/multiple-event-types-in-topic](https://github.com/vdesabou/kafka-docker-playground/tree/master/schema-registry/multiple-event-types-in-topic), the union of references of [other/schema-references/avro.sh](https://github.com/vdesabou/kafka-docker-playground/blob/master/other/schema-references/avro.sh) |
| Schema references: a schema that uses other schemas (Avro named types, JSON Schema `$ref`, Protobuf `import`), nested references, a new version of a reference, a converter that can't resolve them | `topic produce --value <schema> --reference <referenced schema>` (one per reference, dependencies first: each one is registered in the subject named after it, then the value schema with `value.refs`), `schema describe --subject <s>` (references and referenced by), example [other/schema-references/topic-produce-with-references.sh](https://github.com/vdesabou/kafka-docker-playground/blob/master/other/schema-references/topic-produce-with-references.sh) |
| Broker-side schema validation, recovery from a hard delete | [other/broker-schema-validation](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/broker-schema-validation), [other/recover-from-schema-hard-deletion](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/recover-from-schema-hard-deletion) |
| Is Schema Registry slow, failing requests? How many schemas were registered or deleted? | `playground schema metrics`: requests and failed requests per second, average and p99 latency, active connections, schemas created and deleted per format, leader; see the [📊 Observability deep dive](/deep-dive-observability.md) |
| Schema Registry security | any secured `--environment`, examples [other/schema-registry-security-plugin](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/schema-registry-security-plugin), [other/rbac-with-sr-basic-auth-acl](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/rbac-with-sr-basic-auth-acl) |
| ksqlDB: joins, windows, tombstones, deserialization errors, schema evolution | `--enable-ksqldb` on any run, `playground ksqldb sql << 'EOF' … EOF`, `ksqldb list\|describe\|wait`, 27 examples in [ksqldb/](https://github.com/vdesabou/kafka-docker-playground/tree/master/ksqldb) |
| A ksqlDB query is in ERROR, stuck rebalancing, consumes nothing | `playground ksqldb metrics` (queries running, in ERROR, not running, rebalancing; messages consumed and produced per second), then `ksqldb list` and `ksqldb describe --source <its sink>` |
| Flink SQL against Kafka | local: `--enable-flink`, `playground flink sql\|list-jobs\|cancel`, [flink/flink-sql-kafka](https://github.com/vdesabou/kafka-docker-playground/tree/master/flink/flink-sql-kafka); Confluent Cloud: the same commands with `--environment ccloud`, [ccloud/flink-sql-kafka](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/flink-sql-kafka) |
| Kafka Streams | [other/kafka-streams](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/kafka-streams): one stateful app (3 instances) driven by a properties file (drop the customer's `StreamsConfig` in), the customer's Kafka Streams version with `--client-version 3.7.1`, and a script per support topic: `count.sh` (rebalance, warm-up tasks, restore from the changelog), `windowed.sh` (grace period, suppress, out-of-order and late records, `dropped-records-total`), `join.sh` (stream-table join and repartition, foreign-key join and subscription topics, two topics that are not co-partitioned: refused up to 3.1, join results silently lost since 3.2), `eos.sh` (`exactly_once_v2`, a paused instance fenced as a zombie, `read_committed` vs `read_uncommitted`), `serde-errors.sh` (Avro poison pill, deserialization and production exception handlers, schema evolution), `rebalance-protocol.sh` (KIP-1071 `group.protocol=streams`: the broker assigns the tasks, standby replicas as the group config `streams.num.standby.replicas`, `playground streams group` and `streams group-config`). Also the `Kafka streams RocksDB` Grafana dashboard (`--enable-jmx-grafana`), `broker transactions` for `exactly_once_v2` apps stuck on an open transaction |
| A Kafka Streams application rebalances in a loop, an instance is stuck restoring, a stream thread died, `TaskMigratedException`, a fenced producer | `playground streams status` (state, rebalances and time spent in REBALANCING, restarts, active and standby tasks of each instance, tasks not restored yet, known Kafka Streams errors with their advice, consumer group or streams group; `--html` for a timeline of the states and the task assignment, `--sample kafka_streams` to try it without a running example). The customer's Streams logs: `playground analyze logs -f <bundle>` adds the same 🌊 Kafka Streams view and the Kafka Streams known causes |
| Non-Java clients: produce, consume, Avro with Schema Registry, with the Confluent client of the customer's language | one example per client, same CLI (`produce\|consume\|produce-avro\|consume-avro <topic> <config file>`): [other/client-c](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-c), [other/client-dotnet](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-dotnet), [other/client-go](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-go), [other/client-javascript](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-javascript), [other/client-python](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-python), [other/client-rust](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-rust), [other/client-kafkajs](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/client-kafkajs); on Confluent Cloud: [ccloud/client-c](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-c), [ccloud/client-dotnet](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-dotnet), [ccloud/client-go](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-go), [ccloud/client-javascript](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-javascript), [ccloud/client-python](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-python), [ccloud/client-rust](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-rust), [ccloud/client-kafkajs](https://github.com/vdesabou/kafka-docker-playground/tree/master/ccloud/client-kafkajs); all of them: `playground find-example --category client`. The customer's client version: `playground run -f …/start.sh --client-version <version>` (or `CLIENT_VERSION=<version>`) |
| Which version changed this? | `--tag` (Schema Registry and ksqlDB follow it), `--schema-registry-tag`, `--ksqldb-tag`, `playground cp-changelog --from <version> --component schema-registry` |

## 🍪 Deep dives

- [🔰 Schema Registry](/deep-dive-schema.md): subjects, ids, compatibility, deletion, schema linking, data contracts
- [📨 Produce test data](/deep-dive-topic-produce.md): Avro, JSON Schema and Protobuf records, keys, headers, load
- [📥 Read a topic](/deep-dive-topic-consume.md): deserializers, subjects, positioning, assertions
- [🐿️ Flink SQL](/deep-dive-flink.md): run statements, list and cancel jobs, local and Confluent Cloud
- [🧮 ksqlDB](/deep-dive-ksqldb.md): run statements, pull and push queries, wait for queries, an empty table, skipped records and the processing log, tombstones

## 🎬 Bite size sessions

- [🔰 Schema not found after a cleanup](/sessions?id=🔰-schema-not-found-after-a-cleanup)
- [📨 Produce realistic test data](/sessions?id=📨-produce-realistic-test-data)
- [📥 Read a topic](/sessions?id=📥-read-a-topic)

## 🧪 A support case in 3 commands

"Our producer gets `Schema being registered is incompatible`": register the customer's current version under their
rule, then ask the registry about the new one, without registering anything.

```bash
playground start-environment --environment plaintext

# the customer's rule and their current version (their files)
playground schema set-compatibility --subject orders-value --compatibility BACKWARD && playground schema register --subject orders-value < order-v1.avsc

# the verdict on their new version, and the field that breaks it
playground schema diff --subject orders-value --to @order-v2.avsc
```

Then add a default to the new field, check again with `schema check-compatibility`, and produce both versions with
`topic produce` to show the consumers keep working. Turn it into a reproduction model with `playground repro bootstrap`
(see [🛠 Reproduction models](/toolkit-reproduction-models.md)).

## 🧑‍🎓 Academy exercises

Real issues of this area to reproduce and troubleshoot yourself, with the solution of each step hidden until you ask for it ([🧑‍🎓 Playground Academy](/academy.md)):

* ⭐ [Schema Registry: the new version of the producer is refused](/academy?id=schema-registry-the-new-version-of-the-producer-is-refused)
* ⭐ [ksqlDB: the new table stays empty](/academy?id=ksqldb-the-new-table-stays-empty)
* ⭐ [Python client: the producer cannot connect, and says almost nothing](/academy?id=python-client-the-producer-cannot-connect-and-says-almost-nothing)
* ⭐ [ksqlDB: the lookup of one customer is refused, the table isn't queryable](/academy?id=ksqldb-the-lookup-of-one-customer-is-refused-the-table-isnt-queryable)
* ⭐⭐ [Kafka Streams: one application stopped on a bad record, the other one keeps going](/academy?id=kafka-streams-one-application-stopped-on-a-bad-record-the-other-one-keeps-going)
* ⭐⭐ [Schema Registry: the sink fails with Schema not found, but the schema exists](/academy?id=schema-registry-the-sink-fails-with-schema-not-found-but-the-schema-exists)
* ⭐⭐ [Kafka Streams: the minute counts of one sensor miss the readings of a network outage](/academy?id=kafka-streams-the-minute-counts-of-one-sensor-miss-the-readings-of-a-network-outage)
* ⭐⭐⭐ [Kafka Streams: the enriched orders of most customers never come out](/academy?id=kafka-streams-the-enriched-orders-of-most-customers-never-come-out)
* ⭐ [Avro Converter: Unknown magic byte](/academy?id=avro-converter-unknown-magic-byte) (also 🔗 Connect)
* ⭐⭐ [RBAC: the Avro sink connector is denied, on this server](/academy?id=rbac-the-avro-sink-connector-is-denied-on-this-server) (also 🛡️ Platform & security)
* ⭐⭐⭐ [JDBC sink: an incompatible schema breaks the connector](/academy?id=jdbc-sink-an-incompatible-schema-breaks-the-connector) (also 🔗 Connect)

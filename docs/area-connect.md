# 🔗 Connect

For cases about **Kafka Connect** and **connectors**: self-managed (Confluent Platform, CFK) and fully managed (Confluent
Cloud), sinks and sources, converters and transforms, offsets and lag, the dead letter queue, plugin versions, and
customer configs to reproduce. 170+ self-managed and 100+ fully managed connector examples are listed in the
[👾 Content](/content.md) page.

> [!TIP]
> **🐳 A log bundle, with nothing installed but Docker.** `playground analyze logs` is also a public image: run it on
> the Connect worker logs or the support bundle attached to the case, from the folder that holds it, with no clone, no CLI and no environment.
> `--network none`: the logs never leave the machine.
> `docker run --rm --network none -v "$PWD":/data -e KDP_HOST_DIR="$PWD" ghcr.io/vdesabou/kdp-analyze-logs -f <bundle>.zip --sanitize`
> (to try it first: `cd /tmp && docker run --rm --network none -v "$PWD":/data -e KDP_HOST_DIR="$PWD" ghcr.io/vdesabou/kdp-analyze-logs --sample connect_task_failure`).
> More: [🐳 With nothing installed but Docker](/deep-dive-analyze-logs.md?id=🐳-with-nothing-installed-but-docker).

## 🚀 5 commands to try

```bash
# a FileStream sink that sends its records to the DLQ while Schema Registry is down, then replays them: the whole tour
playground run -f "$PWD/other/reprocess-dlq-messages-with-sink-connector/replay-dlq-messages-with-playground.sh"

playground connector diagnose                              # status, digest of the ERROR records, lag and next steps, in one call
playground topic dlq inspect --connector filestream-sink   # failed records grouped by error, with the root cause and the original offsets
playground connector show-lag --connector filestream-sink  # consumer lag of a sink until it reaches 0
playground container logs -c connect --errors              # error digest of the worker logs (without --errors, logs follow and never return)
```

Every self-managed connector example: `playground find-example "<connector>" --category connect`; fully managed:
`--category ccloud`.

## ❓ Your question, the answer

| Question | Command or example |
| --- | --- |
| A connector or a task is `FAILED`, why? | `playground connector diagnose` (`--connector <name>`), `connector status`, `connector tasks`, `container logs -c connect --errors` |
| It is `RUNNING` but writes nothing | `playground connector diagnose`, then `topic dlq inspect` when `errors.tolerance=all` sends the records to the dead letter queue; once fixed, `topic dlq replay` (`--dry-run` first) |
| When did it fail, restart, rebalance? | `playground connector history` (`--since 1h`), `connector restart --only-failed` |
| What happened first: the fault I injected, the rebalance or the failure? | `playground connector history --connector <c> --with-logs`, `playground history --session` |
| A sink lags, its lag is stuck | `playground connector show-lag` (`--max-wait`), `connector offsets get`, `consumer-group describe --group connect-<connector>` |
| Where is a source in its data? Start over, skip records | `playground connector offsets get\|alter\|reset`, `connector create-or-update --offsets '<json>'` (fully managed) |
| Is the connector slow? Where does the task time go? | `playground connector metrics` (`--watch 10s`), `connector benchmark` (drain or steady mode, several `--connector-tag`), `debug thread-dump` + `analyze thread-dump` |
| The customer's connector config: CFK `Connector`, Strimzi `KafkaConnector`, Terraform, `.properties`, `expand=info` dump | `playground connector create-or-update` reads them as they are, `connector convert <file>` turns them into a heredoc for an example, `repro bootstrap --config <file>` builds a reproduction model from them |
| Is this config valid? What differs from the running one? Is it risky although it validates? | `playground connector validate`, `connector diff`, `connector lint` |
| Did the sink lose or duplicate records? Did the source miss rows? | `playground connector reconcile` (topic against table or bucket objects, record by record) |
| What does this transform chain do to a record? | `playground connector smt test` (with the customer's `transforms.*` and a record) |
| Their JSON records have no `schema`/`payload` envelope, and the sink needs a schema: `JsonConverter with schemas.enable requires "schema" and "payload" fields` | `value.converter.schema.content` with the Connect schema in the connector config (KIP-1054, CP 8.2+), instead of `schemas.enable=false` or Schema Registry; example `connect/connect-external-schemas-in-json-converter`, with the failure before the fix and a record that does not match the schema |
| Which version fixed it? What changed between two versions? | `playground connector-plugin changelog --connector-plugin <owner>/<name> --from <version> --grep "<symptom>"`, `connector-plugin config-diff --from <a> --to <b>`, `repro bisect --from <a> --to <b>` |
| Can the customer upgrade the plugin (and to CP 8)? What changes for their config? | `playground connector upgrade-check --from <version> --cp-version 8.0.3 < customer-config` (or `--connector <c>`): ❌ breaking / ⚠️ review / ✅ safe |
| Run the customer's plugin version | `playground run -f <example> --connector-tag <version>` (`--connector-zip` / `--connector-jar` for a patched build) |
| Two versions of the plugin on one worker (CP 8.1+, KIP-891) | `playground run -f <example> --connector-extra-version <version>`, then `connector.plugin.version` in a connector config |
| What does the code do at the customer's version? | `playground connector-plugin sourcecode --connector-plugin <owner>/<name> --connector-tag <version>` (`--grep`, two `--connector-tag` for the diff), `connector-plugin config-key` for one property |
| Which jar, dependency, CVE? | `playground connector-plugin dependencies\|search-jar\|cve-scan` |
| A fully managed connector: which version runs, which config, which offsets? What changed in Confluent Cloud? | `playground connector-plugin fm-versions --connector-plugin confluentinc/<TYPE>`, `playground ccloud-changelog --connector <TYPE> [--around <date>]` (release notes), the fully managed examples `ccloud/fm-*` (`connector status\|offsets\|create-or-update` work the same on Confluent Cloud) |
| Move a self-managed connector to fully managed | `playground connector convert`, the session [🚚 Move a self-managed connector to fully managed](/sessions?id=🚚-move-a-self-managed-connector-to-fully-managed) |
| More logs, without a restart | `playground debug log-level set -p <package> -l TRACE`, `debug log-level get` |
| Customer log bundle, thread dumps, heap dumps | `playground analyze logs -f <bundle>`, `analyze thread-dump\|heap-dump\|gc-logs\|flight-recorder` (on the customer's files too) · 👀 or [`playground analyze watch`](/deep-dive-analyze-logs?id=%f0%9f%91%80-every-download-analyzed-without-typing-anything): every file downloaded to `~/Downloads` analyzed automatically |
| A storage sink (S3, GCS, Azure, HDFS, SFTP): files written? what is in them? gaps, duplicates? | `playground storage wait-for-objects`, `storage ls`, `storage cat` (`--summary`: offsets per partition), `connector reconcile` |
| A connector database: CDC prerequisites, rows landed? | `playground db cdc-check` (archivelog, `wal_level`, binlog, CDC tables…), `db sql << 'EOF' … EOF`, `db wait-for-rows` |
| An HTTP sink: what did the endpoint receive? | `playground tools http-server requests\|set-response\|reset` with the `connect/connect-http-sink` examples |
| Oracle CDC (LogMiner, XStream) lags or is idle | `playground analyze oracle-xstream-report`, `connector oracle-cdc-xstream generate-report`, the [🅾️ Oracle CDC](/deep-dive-oracle-cdc.md) deep dive |
| The worker answers `GET /connectors`, but nothing moves; a Connect pod never becomes ready | `playground connector worker-health` (KIP-1017, CP 7.9+): ✅ 200 `healthy`, ⏳ 503 `starting` (startup not finished), ❌ 500 `unhealthy` with the operation the herder thread is stuck in. Then `playground broker health` and `debug thread-dump --container connect`; example `other/connect-worker-health` (and the Kubernetes probes to write with it) |
| `Error validating license`, `Stored License has expired`, `Missing required configuration "confluent.topic.bootstrap.servers"`, `License topic could not be created`; a community connector needs a license since the upgrade to CP 8.1 | `playground connector diagnose` (🏦 next step), `analyze logs` (📜 known causes); example `other/connect-license` (one script per failure: expired trial, a connector `confluent.*` key, unreachable license topic, invalid key) and the [licensing deep dive](/deep-dive-licensing.md) |
| A worker died and its tasks did not move for 5 minutes | `playground run --enable-multiple-connect-workers`, then `container kill\|stop -c connect3`: the tasks of a follower are kept for `scheduled.rebalance.max.delay.ms`, those of the leader move at once, and the status shows tasks `RUNNING` on a dead worker (💀 in `connector status`); example `other/connect-worker-rebalancing`, which also covers the signed internal requests of KIP-507 (`connect.protocol=sessioned`, the session key in the config topic, `inter.worker.key.ttl.ms`) |
| The plugin is not found after a worker upgrade, or the worker takes 30 s to start | `playground container logs -c connect --no-follow --grep "Scanning plugins with"`, then the `connect-plugin-path list` / `sync-manifests` tool of the worker through `playground container exec`; `plugin.discovery` `hybrid_warn` vs `service_load` (KIP-898, CP 7.6+); example `other/connect-plugin-discovery` |
| `TooManyTasksException` since CP 7.8, exactly-once source refused at creation | KIP-1004 (`tasks.max.enforce`) and KIP-618 (`exactly.once.source.support`, `transaction.boundary`); examples `other/connect-tasks-max-enforce`, `other/connect-exactly-once-source` |
| The same connector under the customer's security | `--environment sasl-ssl\|2way-ssl\|kerberos\|rbac-sasl-plain\|…` on `playground run`, `--environment cfk` for Confluent for Kubernetes |
| Which CP version changed the worker? | `--tag` on any run, `playground cp-changelog --from <version> --component kafka --grep connect` (Kafka Connect is part of Apache Kafka), `repro bisect --tag <a> --tag <b>` |

## 🍪 Deep dives

- [🔌 Deploy a connector](/deep-dive-connector-create-or-update.md): create, update, wait, validate, diff
- [🩺 A connector doesn't work](/deep-dive-connector-troubleshooting.md): `connector diagnose` and the dead letter queue
- [🧭 Offsets and lag](/deep-dive-offsets-and-lag.md): sinks, sources, consumer groups
- [🔀 Test a transform chain on a record](/deep-dive-connector-smt-test.md)
- [🧑‍💻 Connector plugins](/deep-dive-connector-plugin.md): versions, release notes, config keys, source code, jars
- [📈 Benchmark a connector](/deep-dive-connector-benchmark.md)
- [🌤️ Fully managed connectors](/deep-dive-fully-managed.md), [🅾️ Oracle CDC](/deep-dive-oracle-cdc.md)
- [🏦 Licenses](/deep-dive-licensing.md): the worker check of every connector (CP 8.1+), the trial in `_confluent-command`
- [📜 Container logs](/deep-dive-container-logs.md), [🔊 Log levels](/deep-dive-log-levels.md), [🧵 JVM diagnostics](/deep-dive-jvm-diagnostics.md)
- [🕹️ Running examples and changing versions](/deep-dive-run-and-versions.md), [🔐 Secured environments](/deep-dive-secured-environments.md)

## 🎬 Bite size sessions

- [🩺 A sink is RUNNING but writes nothing](/sessions?id=🩺-a-sink-is-running-but-writes-nothing)
- [🔌 The sink fails right after it is deployed](/sessions?id=🔌-the-sink-fails-right-after-it-is-deployed)
- [⏪ The lag of a sink is stuck](/sessions?id=⏪-the-lag-of-a-sink-is-stuck)
- [🕵️ A connector failed: read the logs, live or from a customer bundle](/sessions?id=🕵️-a-connector-failed-read-the-logs-live-or-from-a-customer-bundle)
- [🔀 What does this transform chain do to a record?](/sessions?id=🔀-what-does-this-transform-chain-do-to-a-record)
- [🧑‍💻 The source code of a connector at the customer's version](/sessions?id=🧑💻-the-source-code-of-a-connector-at-the-customers-version)
- [📈 Is version Y slower? Benchmark two versions](/sessions?id=📈-is-version-y-slower-benchmark-two-versions)
- [🚚 Move a self-managed connector to fully managed](/sessions?id=🚚-move-a-self-managed-connector-to-fully-managed)

## 🧪 A support case in 3 commands

"Our sink is `RUNNING` but nothing reaches the destination": `errors.tolerance=all` sends the records it can't convert to
the dead letter queue, here because Schema Registry was unreachable.

```bash
playground run -f "$PWD/other/reprocess-dlq-messages-with-sink-connector/replay-dlq-messages-with-playground.sh" --tag <customer CP version>

# why nothing is written: status, error digest, lag and next steps
playground connector diagnose --connector filestream-sink

# which records failed, with the root cause; then replay them once the cause is fixed
playground topic dlq inspect --connector filestream-sink && playground topic dlq replay --connector filestream-sink --dry-run
```

Then `playground topic dlq replay --connector filestream-sink` and `connector show-lag --connector filestream-sink` to
show the fix. Turn it into a reproduction model with `playground repro bootstrap` (see
[🛠 Reproduction models](/toolkit-reproduction-models.md)), and run it with the customer's plugin version with
`--connector-tag`.

## 🧑‍🎓 Academy exercises

Real issues of this area to reproduce and troubleshoot yourself, with the solution of each step hidden until you ask for it ([🧑‍🎓 Playground Academy](/academy.md)):

* ⭐ [Avro Converter: Unknown magic byte](/academy?id=avro-converter-unknown-magic-byte)
* ⭐ [InsertField SMT: DataException: Only Struct objects supported (sink connector)](/academy?id=insertfield-smt-dataexception-only-struct-objects-supported-sink-connector)
* ⭐ [InsertField SMT: DataException: Only Struct objects supported (source connector)](/academy?id=insertfield-smt-dataexception-only-struct-objects-supported-source-connector)
* ⭐ [InsertField SMT: adding topic, offset and partition not working](/academy?id=insertfield-smt-adding-topic-offset-and-partition-not-working)
* ⭐ [FileStream sink: the new connector skips the records already in the topic](/academy?id=filestream-sink-the-new-connector-skips-the-records-already-in-the-topic)
* ⭐⭐ [StackOverflowError with S3 sink connector](/academy?id=stackoverflowerror-with-s3-sink-connector)
* ⭐⭐ [JDBC source: the updated rows never reach the topic](/academy?id=jdbc-source-the-updated-rows-never-reach-the-topic)
* ⭐⭐ [HTTP sink: tasks.max is 4, but only one task works](/academy?id=http-sink-tasksmax-is-4-but-only-one-task-works)
* ⭐⭐ [HTTP sink: the API answers 400, and errors.tolerance doesn't help](/academy?id=http-sink-the-api-answers-400-and-errorstolerance-doesnt-help)
* ⭐⭐ [Renamed sink connector writes every row again](/academy?id=renamed-sink-connector-writes-every-row-again)
* ⭐⭐ [S3 sink: duplicated records in the bucket after a worker crash](/academy?id=s3-sink-duplicated-records-in-the-bucket-after-a-worker-crash)
* ⭐⭐ [HTTP sink: the same records are sent again and again](/academy?id=http-sink-the-same-records-are-sent-again-and-again)
* ⭐⭐ [Connect: a worker crashed, and 2 tasks stopped for 5 minutes](/academy?id=connect-a-worker-crashed-and-2-tasks-stopped-for-5-minutes)
* ⭐⭐⭐ [JDBC sink RUNNING, but no data in the table](/academy?id=jdbc-sink-running-but-no-data-in-the-table)
* ⭐⭐⭐ [JDBC sink: duplicates in the table after a worker crash](/academy?id=jdbc-sink-duplicates-in-the-table-after-a-worker-crash)
* ⭐⭐⭐ [HTTP sink timeouts: is it the server or the network?](/academy?id=http-sink-timeouts-is-it-the-server-or-the-network)
* ⭐⭐⭐ [Debezium PostgreSQL: the connector is RUNNING, the disk of the database fills up](/academy?id=debezium-postgresql-the-connector-is-running-the-disk-of-the-database-fills-up)
* ⭐⭐⭐ [JDBC sink: an incompatible schema breaks the connector](/academy?id=jdbc-sink-an-incompatible-schema-breaks-the-connector)
* ⭐⭐⭐ [Which version of the HTTP sink brought its HTTP logs?](/academy?id=which-version-of-the-http-sink-brought-its-http-logs)
* ⭐⭐⭐ [FileStream sink: read_committed, and nothing is written](/academy?id=filestream-sink-read_committed-and-nothing-is-written)
* ⭐ [SASL: the sink connector is refused after a password rotation](/academy?id=sasl-the-sink-connector-is-refused-after-a-password-rotation) (also 🛡️ Platform & security)
* ⭐⭐ [TLS: the connector fails when it uses the IP address of the broker](/academy?id=tls-the-connector-fails-when-it-uses-the-ip-address-of-the-broker) (also 🛡️ Platform & security)
* ⭐⭐ [RBAC: the connector runs as its own service account, and is not authorized](/academy?id=rbac-the-connector-runs-as-its-own-service-account-and-is-not-authorized) (also 🛡️ Platform & security)
* ⭐⭐ [OAuth: the connector cannot get its token after a secret rotation](/academy?id=oauth-the-connector-cannot-get-its-token-after-a-secret-rotation) (also 🛡️ Platform & security)
* ⭐⭐ [TLS: the Connect worker does not come back after a hardware swap](/academy?id=tls-the-connect-worker-does-not-come-back-after-a-hardware-swap) (also 🛡️ Platform & security)
* ⭐⭐ [Network: after a maintenance, the sink connector is stuck on some partitions](/academy?id=network-after-a-maintenance-the-sink-connector-is-stuck-on-some-partitions) (also 🛡️ Platform & security)
* ⭐⭐ [Schema Registry: the sink fails with Schema not found, but the schema exists](/academy?id=schema-registry-the-sink-fails-with-schema-not-found-but-the-schema-exists) (also 🌊 Streams, schemas & non-Java)
* ⭐⭐ [SCRAM: the new user of the connector is refused, with the right password](/academy?id=scram-the-new-user-of-the-connector-is-refused-with-the-right-password) (also 🛡️ Platform & security)
* ⭐⭐ [Topic: the deleted topic comes back, with one partition](/academy?id=topic-the-deleted-topic-comes-back-with-one-partition) (also 🖥️ Brokers & clients)
* ⭐⭐⭐ [Kerberos: the connector fails after a restart, Checksum failed](/academy?id=kerberos-the-connector-fails-after-a-restart-checksum-failed) (also 🛡️ Platform & security)
* ⭐⭐⭐ [ACLs: the exactly-once source connector cannot use its transactional id](/academy?id=acls-the-exactly-once-source-connector-cannot-use-its-transactional-id) (also 🛡️ Platform & security)

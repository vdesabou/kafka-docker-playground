# 🍪 Deep dive: `playground connector diagnose` and the dead letter queue

The commands for the most common support question: "my connector doesn't work". `connector diagnose` chains status,
error digest, progress and next steps in one call. When a sink is `RUNNING` but writes nothing, the records usually
went to the dead letter queue (DLQ): `topic dlq inspect` groups them by error with the root cause and the original
offsets, and `topic dlq replay` sends them back once the cause is fixed. Then `connector tasks`, `topics`, `history`,
`metrics` and `restart --only-failed` answer the follow-up questions: how the work is split, what happened before,
whether it moves, how to recover, and `connector lint` catches the risky settings before the connector runs. Takes about 20 minutes to read and run.

> [!TIP]
> In a hurry? Watch the short video session [🩺 A sink is RUNNING but writes nothing](/sessions?id=🩺-a-sink-is-running-but-writes-nothing)
> first. This page goes further: how the commands work under the hood, their gotchas, a hands-on lab and recipes for
> support repros.

| You want | Command |
| --- | --- |
| everything at once: state, errors, lag, what to do next | `playground connector diagnose [--connector <c>]` (`--since 10m`, `--max-findings 5`) |
| what is in the DLQ, and why | `playground topic dlq inspect [--connector <c> \| --topic <dlq>]` |
| only one kind of error | `… inspect --grep "Unknown magic byte"` (Java regex) |
| the groups as data | `… inspect --json` |
| which records of the topic a converter cannot read, before or after the DLQ | `playground topic check-format --topic <t>` (`--partition p --offset o`, `--samples`) |
| what a replay would do | `playground topic dlq replay --connector <c> --dry-run` |
| send the records back to their topic | `playground topic dlq replay --connector <c>` |
| send them somewhere else | `… replay --to <topic>` (`--keep-error-headers` to keep the error headers) |
| which task got which partitions / tables, on which worker | `playground connector tasks [--connector <c>]` (`--all-keys`) |
| the topics it really uses | `playground connector topics [--connector <c>]` (`--reset`) |
| when it failed, how many restarts, what changed in the config | `playground connector history [--connector <c>]` (`--since 12h`, deleted connectors too) |
| what happened first: the states, the errors of the logs and what was done to the environment, in one list | `playground connector history --connector <c> --with-logs` |
| is it moving? records skipped, retried, sent to the DLQ | `playground connector metrics [--connector <c>]` (`--watch 10s`) |
| restart only what is FAILED | `playground connector restart --only-failed` |
| risky settings that validate fine (no DLQ, DLQ replication factor, overrides, converters, secrets) | `playground connector lint [--connector <c>] < config` (`--brokers 3`, `--offline`, `--json`) |

---

## 1. Mental model (the 3 things to remember)

1. **`errors.tolerance` decides between a loud failure and a silent one.** With the default
   (`errors.tolerance=none`), the first record a converter or a transform can't handle **fails the task**: the status
   shows `FAILED` and a stack trace. With `errors.tolerance=all`, the record is skipped, its offset is committed like
   any other, the task stays `RUNNING`, the lag goes to 0, and nothing reaches the destination. The skipped records
   are only visible:
   - in the DLQ, when `errors.deadletterqueue.topic.name` is set (sink connectors only),
   - in the connect log, when `errors.log.enable=true` (`errors.log.include.messages=true` adds the record).

   That's the "RUNNING but writes nothing" case: without `errors.log.enable`, the skipped records leave no ERROR in the
   log (the only one is `ERROR … Topic dlq doesn't exist. Will attempt to create topic`, once, when Connect creates the
   DLQ), and the DLQ is the only trace.

2. **The DLQ is only useful with its context headers.** With
   `errors.deadletterqueue.context.headers.enable=true`, Connect adds `__connect.errors.*` headers to each DLQ record:
   `topic`, `partition`, `offset` of the original record, `connector.name`, `task.id`, `stage`
   (`KEY_CONVERTER`, `VALUE_CONVERTER`, `HEADER_CONVERTER`, `TRANSFORMATION`, `TASK_PUT`…), `class.name`,
   `exception.class.name`, `exception.message` and `exception.stacktrace`. `dlq inspect` decodes them, `dlq replay`
   uses `__connect.errors.topic` to know where to send each record back. Without them, inspect can only say
   `no __connect.errors.* headers`, and replay needs `--to`.

   Also set `errors.deadletterqueue.topic.replication.factor=1` on a single broker: the default is 3 and the DLQ
   topic can't be created otherwise.

3. **Inspect and replay read raw bytes, once, and never delete anything.** A small Java tool (`DlqTool`, compiled once
   and cached in `~/.playground-dlq-tool`) runs in the connect container with the environment's credentials. It reads
   the DLQ from the beginning **up to the end offsets taken when it starts**, with byte-array deserializers: it works
   whatever the format (Avro, Protobuf, JSON Schema, plain JSON, garbage), and replay re-produces keys, values,
   timestamps and the other headers exactly as they are. The DLQ is never truncated: a replayed record that fails again
   is added to the DLQ a second time.

---

## 2. `connector diagnose`: four steps, never blocking

```bash
playground connector diagnose                          # every running connector
playground connector diagnose --connector orders-sink --since 10m --max-findings 5
```

| Step | Self-managed | Fully managed |
| --- | --- | --- |
| 🗺️ 1/4 status | `connector status`: connector and task states, with the trace of a failed task | same, from the Confluent Cloud API |
| 🔥 2/4 errors | `container logs -c connect --errors --since 1h`: de-duplicated ERROR/FATAL records of the **whole worker**, collapsed to their `Caused by:` chain | `connector error-recommendations`, plus a check of the service account ACLs |
| 🐢 3/4 progress | sink `RUNNING`: one `show-lag` snapshot. Sink not `RUNNING`: its committed offsets (`offsets get`). Source: its offsets | same |
| 👉 4/4 next steps | `restart` if FAILED (🔑 whose SASL credentials are refused: the connector's own `*.override.sasl.jaas.config` or the worker's; 🔐 a TLS handshake refused: the `tools cert inspect` command with the address the client used; 🚫 not authorized: the principal and the resource, on RBAC the `rbac role-binding list|create` commands; 🎟️ the OAuth token endpoint refused the client credentials of the connector or of the worker; 🎫 a Kerberos login refused, its message explained: `Checksum failed`, `Message stream modified (41)`, `Clock skew too great (37)`…; 🏦 a license check that failed: expired trial, invalid key, a connector without the license properties of the worker, see the [licensing deep dive](/deep-dive-licensing.md)), `resume` if PAUSED, otherwise (🐢 a task kicked out of its group, 🔒 a `read_committed` sink blocked by an open transaction) run again / thread dump; `show-config`, `container logs --grep`, `connector log-level`, `debug thread-dump` (with `--cluster` in mdc) | `show-config`, `connector logs` |

Then it writes a self-contained **HTML report** to attach to a case, `connector-diagnose-<connector>-<date>.html` in
`--output-dir` (default `/tmp/playground-diagnose`), opened in the browser from a terminal (`--no-open` to skip). It
has one section per connector:

| Section | What it shows |
| --- | --- |
| verdict, tiles, 🔎 findings | FAILED / PAUSED / UNASSIGNED / lag / clean, the root cause of each failed task (its last `Caused by:`), the known causes found in the records naming the connector (authentication, TLS, unknown magic byte…) |
| 🗺️ status | connector and tasks, worker, full trace |
| 🔥 errors | the digest of the worker, split between the records **naming the connector** (`[name\|task-0]`, `id=name-0`) and the rest of the worker, all of them, not only `--max-findings` (fully managed: the error recommendations) |
| 🐢 progress | the lag per partition with a progress bar, or the offsets as a table |
| 👉 next steps, ⚙️ configuration | the commands of step 4/4, the connector configuration with its secrets masked |

Gotchas:

- **It never follows logs and never waits for the lag to reach 0**: it's safe in scripts and for AI agents.
- **The error digest is for the whole worker**, not only this connector: an error of another connector, or of the
  worker itself, shows up too. Narrow it with `--since`.
- **A source connector has no lag**: diagnose prints its offsets. Run it twice and compare to see whether it moves.
- A clean digest doesn't mean no error: tolerated errors (`errors.tolerance=all`) are not logged without
  `errors.log.enable=true`. Look at the DLQ.
- **The lag of a new sink reads `-` for up to a minute** (`consumer lag … is not available (no offset committed yet)`):
  sink offsets are committed every `offset.flush.interval.ms` (60 s by default). Run it again a minute later.
- The exit code doesn't reflect the connector state by default (0, even with a FAILED task; 1 only when no connector
  exists): add `--fail-on-error` (exit 1 when the connector or a task is FAILED, or the connector is not found, also on
  `connector status`), or use `playground connector wait --state RUNNING` in a script. `--json` prints the verdict,
  the findings, the tasks, the lag or offsets and the next steps, with the path of the HTML report (written, not opened).
- **RUNNING is not always running** with several workers: after a worker crashes (or stops cleanly, it is the
  same), the status topic keeps the last state it wrote, so its tasks stay `RUNNING` on it for
  `scheduled.rebalance.max.delay.ms` (5 minutes by default), and a worker back in the group runs nothing until that
  delay expires. `connector status` marks a task on a stopped worker
  with 💀, compares with the `connector-running-task-count` JMX metric of each worker, and warns (`⚠️ task(s) 1,4 shown
  RUNNING on connect2, but connect2 is down: they run nowhere`); `--json` has `worker_down` per task and
  `running_tasks_per_worker`. `healthy` and `--fail-on-error` do not change.
- **You often don't need to run it**: when `connector create-or-update` or `connector wait` find a FAILED connector
  or task while waiting for RUNNING, they run `connector diagnose` themselves before failing, and open its report from
  an interactive terminal (`playground config open-diagnose-report-on-failure false` to only print its path,
  `PG_SKIP_AUTO_DIAGNOSE=1` to get only the status).
- **Each run writes a new report** (the date is in the name): run it twice and open both reports to compare the
  lag or the offsets.

---

## 3. `topic dlq inspect`: from records to causes

```bash
playground topic dlq inspect --connector orders-sink          # the DLQ of that connector (errors.deadletterqueue.topic.name)
playground topic dlq inspect --topic dlq                      # a DLQ by name
playground topic dlq inspect                                  # the DLQ of the only running connector that has one
playground topic dlq inspect --topic dlq --grep "magic byte"  # only the matching errors
playground topic dlq inspect --topic dlq --json | jq '.groups[] | {count, stage, root_cause}'
```

What it prints, one block per group, most frequent first:

```text
🔢 2 record(s) of connector orders-sink, stage VALUE_CONVERTER (io.confluent.connect.avro.AvroConverter)
  ❌ org.apache.kafka.connect.errors.DataException: Failed to deserialize data for topic orders to Avro:
  🌱 root cause: java.lang.IllegalArgumentException: Unknown magic byte!
  📍 original records: topic orders partition 0 offsets 3..4 (2)
  📬 dlq partition 0 offsets 0..1
  🔎 sample value: {"id": 1}
🎓 replay them once the cause is fixed: playground topic dlq replay --topic dlq
```

How it works:

- **Groups** = same connector, stage, exception class **and** exception message. Two records failing with the same
  exception but a different message (a field name, a schema id) end up in two groups.
- **Root cause** = the last `Caused by:` line of `__connect.errors.exception.stacktrace` (shown only when it differs
  from the exception itself).
- **Original records**: min..max offset and count per original topic and partition. The offsets are a range, not a
  list: `3..9 (2)` means two records somewhere between 3 and 9.
- **Sample value**: the first 200 bytes of the first record of the group, non-printable bytes as `.` (an Avro or
  Protobuf payload shows its magic byte and binary fields that way).
- `--grep` is a **Java regex** matched against the exception class, message and root cause only, not the payload.
- `--json` prints `{topic, total, read, skipped_by_grep, groups: [{count, connector, stage, class, exception, message,
  root_cause, original_topics, dlq_offsets, sample_value}]}`.
- It also writes a self-contained **HTML report**, `dlq-<topic>-<date>.html` in `--output-dir` (default
  `/tmp/playground-dlq-inspect`), opened in the browser from a terminal (`--no-open` to skip). The report has:
  - the known causes with what to do (unknown magic byte, serialization error, authentication…), the same as `analyze logs`
  - a missing `__connect.errors.*` headers warning
  - when the records arrived (their timestamps)
  - one card per group: original offsets, sample value, and a `dlq replay --grep … --dry-run` for that group

Gotchas:

- **It reads the whole DLQ** (up to `--max-messages`, default 10000), including records already replayed: after a
  replay that failed again, the counts double.
- Without `--topic` or `--connector`, it uses the DLQ of the only running connector that has one, and fails when
  several connectors have one.
- **Fully managed**: the DLQ of a connector is `dlq-<lcc id>` (or its `errors.deadletterqueue.topic.name`, where
  `${connector}` stands for the lcc id). `--connector` resolves it for you.
- The first run downloads `kafka-clients` from Maven Central and compiles the tool in an `eclipse-temurin:17-jdk`
  container: slow once, then cached.
- To see the raw records: `playground topic consume -t dlq --last 1` prints the `__connect.errors.*` headers on the
  record's line (the new lines of the stack trace as `\n`), and `--json` gives them as a map:
  `playground topic consume -t dlq --json | jq -r '.headers["__connect.errors.exception.stacktrace"]'`.

---

## 4. `topic dlq replay`: once the cause is fixed

```bash
playground topic dlq replay --connector orders-sink --dry-run                       # how many records, to which topics
playground topic dlq replay --connector orders-sink                                 # back to their original topics
playground topic dlq replay --connector orders-sink --grep "magic byte" --to retry  # one kind of error, elsewhere
```

What a replayed record looks like:

| Part | After replay |
| --- | --- |
| key, value | the exact bytes of the DLQ record (which are the bytes of the original record) |
| timestamp | the DLQ record's timestamp, which Connect copied from the original record: the replayed record keeps the original time |
| headers | kept, except the `__connect.errors.*` ones (kept with `--keep-error-headers`) |
| topic | `__connect.errors.topic`, or `--to` |
| partition | **chosen by the producer** (key hash, or sticky partitioner for a null key), not the original partition |
| offset | a new one, at the end of the topic |

Gotchas:

- **Fix first, replay second.** Replaying without a fix sends the records through the same failure: they land in the
  DLQ again, now twice. `--dry-run` costs nothing.
- **Records without `__connect.errors.topic`** (context headers disabled) are skipped with a warning: use `--to`.
- **Only records already in the DLQ when the command starts are read**, so a replay can't loop on its own output, even
  with `--to` set to a topic the same connector writes to its DLQ.
- The replay produces with `acks=all`. A produce error stops it (`could not produce`, exit 1): records produced before
  the error stay produced.
- Ordering per key is kept inside one replay, but the replayed records come after the newer ones already in the topic.
- The sink commits its offsets as usual: the replayed records are new offsets, so `show-lag` shows them being
  consumed (`playground connector show-lag --connector <c> --max-wait 120`).

---

## 5. Beyond diagnose: `tasks`, `topics`, `history`, `metrics`, `restart --only-failed`, `lint`

`connector diagnose` answers "what is wrong right now". Five narrower commands answer the follow-up questions: how the
work is split, what the connector touched, what happened before, whether it moves, and how to recover without touching
the healthy tasks. All of them take `--connector <c>` (every connector without it) and, except `restart`, `--json`.

| Question | Command | Reads |
| --- | --- | --- |
| why does one task do all the work? which worker runs which task? | `connector tasks` | `/status`, `/tasks` (the config of each task), and for a sink the consumer group `connect-<c>` |
| which topics does it really use? (`topics.regex`, a source with a topic per table) | `connector topics` | `/connectors/<c>/topics` (KIP-558 active topics) |
| when did it fail? how many restarts? what changed in the config before? | `connector history` | the `connect-status` and `connect-configs` topics |
| is it making progress? how many records were skipped, retried, sent to the DLQ? | `connector metrics` | the JMX task metrics of the worker(s) running the tasks, plus the connector's own MBeans |
| restart only what is broken | `connector restart --only-failed` | `/status`, then `restart?includeTasks=true&onlyFailed=true` |
| will this config lose records or fail later, although it validates? | `connector lint` | the config only (stdin or the running one), plus the broker count, partitions and worker override policy of the running environment |

### `connector tasks`: how the work is split

```bash
playground connector tasks --connector orders-sink
# 🧵 Tasks of 🌎onprem connector orders-sink (sink, connector RUNNING, on connect:8083, tasks.max=1, 1 task(s))
# Task   State            Worker                   Partitions
# 0      🟢 RUNNING       connect:8083             orders-0
playground connector tasks --connector jdbc-source --all-keys     # the whole config of each task
```

- **A connector splits its work in the task configs**: `tasks` shows, under each task, only the keys whose value differs
  between tasks or from the connector config (`⚙️  tables=…` for a JDBC source, `task.id`, files…). When they are all
  the same: `⚙️ All the tasks have the same config as the connector (use --all-keys to see it)`. Secrets are masked.
- **Partitions** (sinks only) come from `kafka-consumer-groups --describe` on `connect-<c>` (or
  `consumer.override.group.id`), matched on the client id `connector-consumer-<c>-<task>`. A task without partition
  prints `- (no partition assigned)`, and the summary explains it: `tasks.max` is higher than the number of
  partitions, or the group is rebalancing.
- With several workers, a `👷 Tasks per worker:` summary shows the balance after a rebalance.
- **`tasks.max` is a maximum**: a source can create fewer tasks (one JDBC task per table at most), or none until it
  finds work (`⚠️ The connector has no task`).
- A failed task shows the first line of its trace (`↳ …`). Fully managed: state only, the config and worker of a task
  are not exposed.

### `connector topics`: what it touched

```bash
playground connector topics --connector orders-sink
# 📚 Active topics of 🌎onprem connector orders-sink (1):
# orders
playground connector topics --connector orders-sink --reset    # empty the list, it fills again from now on
```

- The list **only grows** while the connector runs: a topic used once a week ago is still there. `--reset` starts it
  over, then run the scenario again to see what is used now.
- A source lists the topics it wrote to, a sink the topics it consumed from. Each topic is also in `connector history`
  (`📚 first use of topic …`, with the date).
- Self-managed, CP 5.5+, `topic.tracking.enable=true` on the worker (the default); `--reset` also needs
  `topic.tracking.allow.reset=true` (the default).

### `connector history`: what happened before

```bash
playground connector history --connector strict-sink            # deleted connectors too
playground connector history --since 1h                         # every connector, recent events only
```

What it prints (times and generations vary from run to run):

```text
🕰️ History of 🌎onprem connector strict-sink
2026-10-31 09:12:03 UTC  🆕 config      created (FileStreamSinkConnector, tasks.max=1)
2026-10-31 09:12:04 UTC  🟢 connector   RUNNING on connect:8083 (generation 2)
2026-10-31 09:12:04 UTC  🧵 tasks       1 task config(s) committed
2026-10-31 09:12:05 UTC  🟢 task 0      RUNNING on connect:8083 (generation 3)
2026-10-31 09:12:06 UTC  🛑 task 0      RUNNING → FAILED on connect:8083 (generation 3)
                                        ↳ org.apache.kafka.connect.errors.ConnectException: Tolerance exceeded in error handler
2026-10-31 09:12:31 UTC  🗑️  connector   connector deleted
2026-10-31 09:12:31 UTC  🗑️  connector   status removed (connector deleted)
2026-10-31 09:12:31 UTC  🗑️  task 0      status removed (connector deleted)
🧾 1 failure(s) (task 0: 1), 0 recovery(ies) after a failure, 0 config change(s), deleted
```

- **It reads the internal topics of the connect cluster** from the beginning, not the REST API: the past states are
  there, with the worker and generation of each one, every config change key by key (`+ key=value`, `- key`,
  `key: old → new`), pause / stop / resume (`🎯 target state …`), task configs committed and the deletion.
- **The summary** counts the failures per task, the recoveries (back to `RUNNING` after a `FAILED`), the config changes,
  and gives the current state of the connector and each task with its age (`task 0: RUNNING on connect:8083 for 2h`).
- **These topics are compacted**: on a long-running cluster, only the last record of each key is kept for sure. The
  full timeline is reliable for recent events; for a customer's cluster, take it as a lower bound.
- Topic names come from the worker properties (`config.storage.topic`, `status.storage.topic`); `--config-topic` /
  `--status-topic` override them. Self-managed only.

#### `--with-logs`: what happened first?

`--with-logs` merges three sources into one time-ordered list, with the time since the previous event:

| Source | What it adds |
| --- | --- |
| 📋 topics | the events above: states with worker and trace, config changes |
| 📜 logs | the incident timeline of `playground analyze logs --from-containers` (the container logs are saved and analyzed first, about 10 seconds): the errors, known causes, restarts and config changes of this connector, and the events of the workers, brokers and controllers that have no connector (rebalances, members removed by the coordinator, controller changes, ISR shrinks, long GC pauses, processes started or stopped). WARN records without connector and the other components (Control Center, Schema Registry…) are left out |
| 🛠️ playground | what was done to the environment since it started: the playground commands that change it (`container kill\|restart\|pause`, `debug block-traffic\|degrade-traffic\|clock\|dns\|resources`, `connector create-or-update\|update\|delete\|restart\|pause\|offsets alter`, `topic produce\|create\|delete\|add-partitions`, `broker stop\|start\|rolling-restart`, quotas, schemas…), with their exit code. The commands aimed at another connector are left out |

```bash
playground connector history --connector http-source --with-logs
```

```text
   19 event(s): 📋 5 from the internal topics, 📜 11 from the logs, 🛠️  3 playground action(s)
2026-11-26 12:30:29 UTC     +0s  📜 controller  👑 a new active controller (epoch 1)
2026-11-26 12:30:39 UTC     +8s  📜 connect     🔄 Connect worker started (DistributedConfig logged)
2026-11-26 12:31:21 UTC    +42s  📋 config      🆕 created (HttpSourceConnector, tasks.max=1)
2026-11-26 12:31:21 UTC     +0s  📜 connect     🔌 connector http-source (re)configured
2026-11-26 12:31:24 UTC     +3s  📋 connector   🟢 RUNNING on connect:8083 (generation 2)
2026-11-26 12:31:24 UTC     +0s  📋 task 0      🟢 RUNNING on connect:8083 (generation 3)
2026-11-26 12:31:24 UTC     +0s  📜 connect     🔄 rebalance of the worker group connect-cluster
2026-11-26 13:51:03 UTC  +79min  🛠️  playground  playground container pause --container pg-session-log-test-nonexistent ❌ exit code 1
```

- **The playground actions come from `playground-session.log`** (repository root, next to `playground.ini`, secrets
  masked). `playground history --session` prints it alone (`--json`). It is reset by `playground run` and
  `playground start-environment`, and kept by `playground stop` until the next start. Read-only commands are never
  recorded, nor the `playground` commands that a recorded command runs itself. `PLAYGROUND_SESSION_LOG_DISABLED=1`
  turns it off.
- **The log times have no milliseconds** (and are UTC, like the containers): within one second, the order is playground
  action, then topics, then logs.
- `--json` adds a `timeline` list to each connector (`ts`, `time`, `source`, `what`, `text`, `details`, `delta_ms`),
  next to its `events` and `summary`.
- A repro with fault injection gets its sequence for free: `debug block-traffic` at 10:42:05, the rebalance in the
  connect log, then `RUNNING → FAILED` in `connect-status`.

### `connector metrics`: is it moving?

```bash
playground connector metrics --connector orders-sink
playground connector metrics --connector jdbc-sink --watch 10s   # while a load runs
```

- **One column per task**: throughput (records read / sent per second for a sink, polled / written for a source, and
  totals since the task started), time (average and max `put` or `poll` batch, offset commit failures, running and
  pause ratios) and errors (`record errors`, `records skipped`, `retries`, DLQ produce requests, `last error`).
- **`🧩 Metrics of the connector itself`**: every other MBean with a `connector=<c>` key or a Debezium
  `server=<topic.prefix>` (Debezium, Oracle XStream, MongoDB, Oracle CDC…).
- **`🔎 What stands out:`** turns them into findings with the next command, for example
  `⚠️ task 0: <n> record error(s), <n> skipped, <n> sent to the DLQ` then `↳ playground topic dlq inspect --connector <c>`,
  a task that never got a record, a slow `put` (`🐢 … the target system is slow`), a Debezium connector behind the
  source, disconnected, with a full queue or snapshotting. Otherwise `✅ Nothing stands out`.
- Rates are the averages Kafka Connect computes over its last samples (about a minute): right after a burst, they lag
  behind. Totals reset when a task restarts. For a throughput number, use
  [`connector benchmark`](/deep-dive-connector-benchmark.md).
- Read over JMX with the `kafka-jmx` tool of the connect image (no restart). Fully managed: the Telemetry API
  (`connector display-metrics-api`). Not on cfk (`playground get-jmx-metrics -c connect-0 --domain kafka.connect`).
- `connector metrics --worker`: the connect workers instead of one connector (connectors and tasks per worker, startup
  failures, rebalances, heartbeats).

### `connector restart --only-failed`: recover without touching the rest

```bash
playground connector restart --only-failed                       # every connector
playground connector restart --connector orders-sink --only-failed
# ✅ Nothing is FAILED in 🌎onprem connector orders-sink, skipping it
playground connector restart --connector orders-sink --task-id 0  # one task
```

- With something FAILED: `🩹 Restarting the FAILED task(s) 0 of 🌎onprem connector <c>` (`the connector instance and
  FAILED task(s) …` when the connector itself failed), through the KIP-745 call
  (`restart?includeTasks=true&onlyFailed=true`, CP 7.0+); older versions and fully managed connectors restart each
  FAILED task one by one.
- A plain `connector restart` restarts the connector instance and every task: the healthy tasks rebalance too, which
  can hide a timing problem (or create one). In a repro with several connectors, `--only-failed` is the safe default.
- **Restart after the fix**, not before: a task that fails on a record fails again on the same record (its offset was not
  committed). `connector history` then shows a `RUNNING → FAILED` per restart.

### `connector lint`: catch the silent settings before it runs

`connector validate` only reports what the plugin rejects. `errors.tolerance=all` without a DLQ, a DLQ that needs 3
replicas on a single broker, `tasks.max` above the number of partitions, an Avro converter set on the connector without
its `schema.registry.url`, overrides refused by `connector.client.config.override.policy`, a password in clear text…
all validate fine. `connector lint` reads the same inputs as `validate` (json, CFK / Strimzi resource, terraform,
`.properties`, `expand=info` dump; `--connector <c>` alone for the running one) and prints one warning per risky key,
with why and the fix:

```bash
playground connector lint --connector orders-sink << 'EOF'
{ ..., "errors.tolerance": "all", "errors.deadletterqueue.topic.name": "dlq" }
EOF
# 🧪 orders-sink (org.apache.kafka.connect.file.FileStreamSinkConnector, sink)
# 🔴 HIGH   errors.deadletterqueue.topic.replication.factor = 3 (default)
#           why: the dead letter queue needs 3 replicas but the cluster has 1 broker(s): its creation fails and the task fails at startup
#           fix: set errors.deadletterqueue.topic.replication.factor=1 (or create the topic beforehand)
# ❌ 1 warning(s), 0 note(s)
```

- No environment is needed: the broker count, the partitions of the topics of a sink and the override policy of the
  worker are read from the running environment when there is one (`--offline` to skip), and `--brokers 3` gives the size
  of the customer's cluster.
- Exit code 1 when there is at least one 🔴 HIGH, 🟠 MEDIUM or 🟡 LOW warning; 🔵 INFO notes (a JsonConverter expecting the
  `schema` / `payload` envelope, a single task Debezium connector with `tasks.max` > 1) do not count. `--json` for scripts.

---

## 6. Hands-on lab (≈10 min)

A FileStream sink reading an Avro topic that also contains two plain JSON records.

```bash
playground start-environment --environment plaintext \
  --docker-compose-override-file "${PWD}/connect/connect-filestream-sink/docker-compose.plaintext.yml"
playground topic produce -t orders --nb-messages 3 < scripts/cli/predefined-schemas/avro/customer.avsc
playground topic produce -t orders --nb-messages 2 --value '{"id": %g}'           # no magic byte
```

**Before any connector: which records will a converter fail on?**

```bash
playground topic check-format --topic orders
#    value
#    partition  offsets      records  format
#    0          0-2          3        Avro, schema id 1 (orders-value v1)
#    0          3-4          2        JSON, no schema  ❌
#    ❌ 2 values are plain JSON (no schema), the others are in the Schema Registry wire format: partition 0 offsets 3-4
#       👉 a sink with value.converter=AvroConverter (or Protobuf / JsonSchema) fails with 'Unknown magic byte!' at partition 0 offset 3
# exit code 1                           <- the two records the next steps send to the DLQ
```

**Step 1: the default is a loud failure**

```bash
playground connector create-or-update --connector strict-sink --no-wait << 'EOF'
{
  "tasks.max": "1",
  "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
  "topics": "orders",
  "file": "/tmp/strict.txt",
  "value.converter": "io.confluent.connect.avro.AvroConverter",
  "value.converter.schema.registry.url": "http://schema-registry:8081"
}
EOF
playground connector wait --connector strict-sink --state FAILED --max-wait 60
playground connector diagnose --connector strict-sink --since 5m --max-findings 3
# 🗺️  1/4 status
# strict-sink   ✅ RUNNING  0:🛑 FAILED   tasks: org.apache.kafka.connect.errors.ConnectException: Tolerance exceeded in error handler
# Caused by: org.apache.kafka.connect.errors.DataException: Failed to deserialize data for topic orders to Avro:
# Caused by: org.apache.kafka.common.errors.SerializationException: Error deserializing schema ID
# Caused by: java.lang.IllegalArgumentException: Unknown magic byte!
# 🔥 2/4 errors: digest of connect ERROR/FATAL records since 5m (whole worker, not only this connector)
# 🔴 ERROR x1 … WorkerSinkTask{id=strict-sink-0} Task threw an uncaught and unrecoverable exception …
# 🐢 3/4 progress: committed offsets of sink strict-sink (no lag while the connector and all its tasks are not RUNNING)
# { "offsets": [] }                     <- it failed on offset 3, before its first commit
# 👉 4/4 next steps    🔥 a task or the connector FAILED … playground connector restart --connector strict-sink
# ✅ HTML report saved: /tmp/playground-diagnose/connector-diagnose-strict-sink-<date>.html   <- 🔴 Task 0 FAILED on connect:8083 …
playground connector delete --connector strict-sink
```

**Step 2: `errors.tolerance=all`, a silent one**

```bash
playground connector create-or-update --connector orders-sink << 'EOF'
{
  "tasks.max": "1",
  "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
  "topics": "orders",
  "file": "/tmp/orders.txt",
  "value.converter": "io.confluent.connect.avro.AvroConverter",
  "value.converter.schema.registry.url": "http://schema-registry:8081",
  "errors.tolerance": "all",
  "errors.deadletterqueue.topic.name": "dlq",
  "errors.deadletterqueue.topic.replication.factor": "1",
  "errors.deadletterqueue.context.headers.enable": "true"
}
EOF
playground topic wait-for-records --topic dlq --min-expected-messages 2 --max-wait 120
playground connector diagnose --connector orders-sink --since 1m
# orders-sink   ✅ RUNNING  0:🟢 RUNNING
# 🔴 ERROR x1 … Topic dlq doesn't exist. Will attempt to create topic.   <- no ERROR for the 2 skipped records
# 🐢 consumer lag for 🌎onprem connector orders-sink is not available (no offset committed yet)   <- first minute
playground container exec --container connect --command "wc -l < /tmp/orders.txt"
# 3                                     <- the 3 Avro records; the 2 JSON ones went to the DLQ
```

**Step 3: what went to the DLQ, and why**

```bash
playground topic dlq inspect --connector orders-sink
# 📊 2 records in 1 group(s), most frequent first
# 🔢 2 record(s) of connector orders-sink, stage VALUE_CONVERTER (io.confluent.connect.avro.AvroConverter)
#   🌱 root cause: java.lang.IllegalArgumentException: Unknown magic byte!
#   📍 original records: topic orders partition 0 offsets 3..4 (2)
# ✅ HTML report saved: /tmp/playground-dlq-inspect/dlq-dlq-<date>.html   <- 🧲 Unknown magic byte: 2 record(s) in 1 group(s)
playground topic dlq inspect --topic dlq --grep 'magic byte' --json | jq -c '.groups[] | {count, stage, exception, original_topics}'
# {"count":2,"stage":"VALUE_CONVERTER","exception":"org.apache.kafka.connect.errors.DataException","original_topics":[{"topic":"orders","partition":"0","first_offset":3,"last_offset":4,"count":2}]}
```

**Step 4: the fix is a JSON sink for these records, so replay them there**

```bash
playground connector create-or-update --connector orders-json-sink << 'EOF'
{
  "tasks.max": "1",
  "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
  "topics": "orders-json",
  "file": "/tmp/orders-json.txt",
  "value.converter": "org.apache.kafka.connect.json.JsonConverter",
  "value.converter.schemas.enable": "false"
}
EOF
playground topic dlq replay --connector orders-sink --to orders-json --dry-run
# 📤 2 record(s) to topic orders-json   🧪 2 records would be replayed
playground topic dlq replay --connector orders-sink --to orders-json
# ✅ 2 records replayed
playground connector show-lag --connector orders-json-sink --max-wait 90      # about a minute: the first offset commit
playground container exec --container connect --command "cat /tmp/orders-json.txt"
# {id=1}
# {id=2}
playground topic consume -t orders-json
# CreateTime:2026-10-23 12:44:32.921|Partition:0|Offset:0|Headers:NO_HEADERS|Key:null|Value:{"id": 1}
#            ^ the time of the original record           ^ error headers stripped
```

**Step 5: replay without a fix, and watch the DLQ grow**

```bash
playground topic dlq replay --connector orders-sink     # back to orders: AvroConverter fails again
playground topic wait-for-records --topic dlq --min-expected-messages 4 --max-wait 60
playground topic dlq inspect --connector orders-sink
# 🔢 4 record(s) of connector orders-sink, stage VALUE_CONVERTER (io.confluent.connect.avro.AvroConverter)
#   📍 original records: topic orders partition 0 offsets 3..6 (4)     <- the replayed copies are offsets 5..6
#   📬 dlq partition 0 offsets 0..3
```

**Step 6: the follow-up commands**

```bash
playground connector history --connector strict-sink        # deleted in step 1
# 🕰️ History of 🌎onprem connector strict-sink
# … 🛑 task 0      … FAILED on connect:8083 (generation …)
#                                         ↳ org.apache.kafka.connect.errors.ConnectException: Tolerance exceeded in error handler
# … 🗑️  connector   connector deleted
# 🧾 1 failure(s) (task 0: 1), 0 recovery(ies) after a failure, 0 config change(s), deleted
playground connector tasks --connector orders-sink
# 🧵 Tasks of 🌎onprem connector orders-sink (sink, connector RUNNING, on connect:8083, tasks.max=1, 1 task(s))
# 0      🟢 RUNNING       connect:8083             orders-0
playground connector topics --connector orders-sink
# 📚 Active topics of 🌎onprem connector orders-sink (1):
# orders
playground connector metrics --connector orders-sink
# 📈 Task metrics of 🌎onprem connector orders-sink (sink, connector RUNNING)
# records skipped   …
# 🔎 What stands out:
# ⚠️ task 0: … record error(s), … skipped, … sent to the DLQ
#    ↳ playground topic dlq inspect --connector orders-sink
playground connector restart --only-failed
# ✅ Nothing is FAILED in 🌎onprem connector orders-sink, skipping it
```

```bash
playground stop
```

---

## 7. Recipes for support repros

| Customer symptom | Command |
| --- | --- |
| "the connector is RUNNING but nothing arrives" | `connector diagnose`: lag 0 + clean logs + a DLQ in the config → `topic dlq inspect` |
| "the task is FAILED" | `connector diagnose`: the trace in 1/4 and the digest in 2/4, then `connector restart` after the fix (`--only-failed` to leave the RUNNING tasks alone, in every connector) |
| "one task does all the work", "task 3 is idle" | `connector tasks`: the config each task got (`tables` of a JDBC source...) and, for a sink, the partitions of each task (`- (no partition assigned)` when `tasks.max` is above the number of partitions) |
| "which topics does this connector really use?" (`topics.regex`, a source with a topic per table) | `connector tasks` for the split, `connector topics` for the active topics (`--reset` to start the list over) |
| "which records failed, and since when?" | `dlq inspect`: original topic / partition / offset range per error, `--json` for the full list |
| "`Unknown magic byte!` in the DLQ" | produce raw records to an Avro topic (`topic produce --value '{"id": %g}'`, see the [`topic produce` deep dive](/deep-dive-topic-produce.md)), sink with `AvroConverter` |
| "which records are not Avro? is schema id N in this registry? which converter for this topic?" | `topic check-format --topic <t>`: the format of each key and value per partition and offset range, the converter error each range gives, the converters to use |
| "plugin not found after we changed the worker config / upgraded", "the worker takes 30 s to start" | `other/connect-plugin-discovery`: `plugin.discovery` `hybrid_warn` (default) vs `service_load` (a plugin without a ServiceLoader manifest is not loaded: `Failed to find any class that implements Connector`, `connector diagnose` names it), `connect-plugin-path list` / `sync-manifests`, the `Scanning plugins with ReflectionScanner took N ms` line |
| "a worker died and its tasks did not move for 5 minutes", "tasks moved at once on a restart" | `playground run --enable-multiple-connect-workers`, then `container kill -c connect3` (crash) or `container stop -c connect3` (clean): the tasks of a follower are kept for `scheduled.rebalance.max.delay.ms` either way, those of the leader move at once. During the delay the REST API still shows the tasks of the dead worker `RUNNING` on it (nobody updates the status topic): `connector status` flags them (💀, JMX `connector-running-task-count` of each worker). The **leader** gets no delay. Exercise: [Connect: a worker crashed, and 2 tasks stopped for 5 minutes](/academy?id=connect-a-worker-crashed-and-2-tasks-stopped-for-5-minutes). Example: `other/connect-worker-rebalancing` |
| "`Internal request contained invalid signature`", "`This worker does not support the 'HmacSHA1' key signing algorithm`", "no new task configuration is written" | KIP-507: with `connect.protocol=sessioned` the internal REST requests between workers are signed with a session key the leader writes in the **config topic** and rotates every `inter.worker.key.ttl.ms`. An invalid signature is a worker holding an older key (it cannot read the config topic, or it was paused); the algorithm message is a configuration mismatch (`inter.worker.signature.algorithm`, `inter.worker.verification.algorithms`) to fix and restart. Example: `other/connect-worker-rebalancing` |
| "the worker answers but nothing works", "our liveness probe sees a healthy worker while connectors are stuck", "the pod never becomes ready" | `playground connector worker-health` (KIP-1017, CP 7.9+): `GET /health` is served by the herder tick thread, so ⏳ 503 `starting` means startup is not finished (the internal topics cannot be read, the group cannot be joined) and ❌ 500 `unhealthy` means the thread is blocked (the message says what it is doing, for example `The worker is currently ensuring membership in the cluster, which began at …`), while `GET /` and `GET /connectors` keep answering from memory. Example: `other/connect-worker-health` |
| "the connector is FAILED with `TooManyTasksException` since the upgrade to CP 7.8+" | KIP-1004: the connector generates more task configs than `tasks.max`, which used to be a WARN only. Raise `tasks.max`, or `tasks.max.enforce=false` as a temporary escape hatch (deprecated). The connector can be FAILED while its existing tasks still run: the check happens when the task configs are generated. Example: `other/connect-tasks-max-enforce` |
| "exactly-once source: the connector is refused at creation, or it re-read everything after we changed its offsets topic" | `other/connect-exactly-once-source`: `exactly.once.support=required` is a preflight check done by the plugin (`does not implement the API required for preflight validation`), `transaction.boundary=connector` needs a connector that defines them, and `offsets.storage.topic` on a running connector makes it start over (`broker transactions list` shows the `<group.id>-<connector>-<task>` id) |
| "schema registry was down for an hour" | `playground container kill -c schema-registry`, produce, restart it, `dlq replay` (the 🩺 video session) |
| "we set `errors.retry.timeout` but the records still went to the DLQ when schema registry was down" | only `org.apache.kafka.connect.errors.RetriableException` is retried. An unreachable registry (`NetworkException` in `dlq inspect`) goes to the DLQ at once, and so does a 503 with the default `AssociatedNameStrategy` of CP 8.x (`DataException`, `error code: 50301`). A 503 is retried only with `value.converter.value.subject.name.strategy=io.confluent.kafka.serializers.subject.TopicNameStrategy`. `other/reprocess-dlq-messages-with-sink-connector/errors-retry-timeout.sh` |
| "an SMT drops records into the DLQ" | stage `TRANSFORMATION` in `dlq inspect`; test the chain with `playground connector smt test` |
| "it failed last night", "it keeps restarting", "what changed before it broke?" | `connector history`: every state of the connector and of each task with the worker and the first line of the trace, each config change key by key, pause / resume / delete, then a summary (`--since 12h`, `--json`; deleted connectors too) |
| "the DLQ has no error details" | `errors.deadletterqueue.context.headers.enable=true` (`playground connector snippets --dlq` prints the DLQ block), and `--to` for replay |
| "replay only one kind of error" | `dlq replay --grep "<exception or root cause>" --dry-run`, then without `--dry-run` |
| "fully managed connector, records missing" | `connector diagnose` (error recommendations + ACL check), `dlq inspect --connector <name>` (`dlq-<lcc id>`) |
| "is it making progress? how many records were skipped?" | `connector metrics`: rates and totals per task, records failed / skipped / retried / sent to the DLQ, put and poll time, Debezium lag, queue and snapshot (`--watch 10s` during a load, `--json`) |

In a repro model, assert on the DLQ instead of reading it by eye:

```bash
playground topic wait-for-records --topic dlq --min-expected-messages 10 --max-wait 120
nb=$(playground topic dlq inspect --topic dlq --json | jq '[.groups[] | select(.stage == "VALUE_CONVERTER") | .count] | add // 0')
[ "$nb" == "10" ] || { logerror "❌ expected 10 value converter failures in the DLQ, got $nb"; exit 1; }
```

---

## 8. Cheat sheet

```bash
playground connector metrics  [--connector <c>] [--watch 10s | --json]
playground connector diagnose [--connector <c>] [--since 1h] [--max-findings 15] [--output-dir /tmp/playground-diagnose] [--no-open] [--verbose]
playground connector history  [--connector <c>] [--since 12h] [--json]
playground connector history --connector <c> --with-logs  # + the container logs and the playground actions of the session
playground topic dlq inspect  [--connector <c> | --topic <dlq>] [--grep <java regex>] [--max-messages 10000] [--json] [--output-dir <dir>] [--no-open]
playground topic dlq replay   [--connector <c> | --topic <dlq>] [--to <topic>] [--grep <java regex>] [--keep-error-headers] [--dry-run]
playground connector restart  [--connector <c>] [--task-id <n> | --only-failed]
playground connector tasks    [--connector <c>] [--all-keys] [--json]
playground connector topics   [--connector <c>] [--reset | --json]
```

```json
"errors.tolerance": "all",
"errors.deadletterqueue.topic.name": "dlq",
"errors.deadletterqueue.topic.replication.factor": "1",
"errors.deadletterqueue.context.headers.enable": "true",
"errors.log.enable": "true",
"errors.log.include.messages": "true"
```

- `errors.tolerance=none` (default): FAILED and a trace. `all`: RUNNING, lag 0, records in the DLQ.
- Context headers = error details + automatic replay target.
- Inspect groups by connector, stage, exception and message. `--grep` matches the error, not the payload.
- Replay: exact bytes, error headers stripped, new partition and offset, DLQ never truncated. Fix first.
- Diagnose and dlq inspect also write an HTML report per run (diagnose: verdict, traces, records naming the connector,
  lag, masked config; dlq inspect: known causes, arrival time, groups, replay commands).
- Sources: [`connector/diagnose.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/cli/src/commands/connector/diagnose.sh),
  [`tools/connector-diagnose/diagnose_report.py`](https://github.com/vdesabou/kafka-docker-playground/blob/master/tools/connector-diagnose/diagnose_report.py),
  [`tools/dlq-tool/dlq_report.py`](https://github.com/vdesabou/kafka-docker-playground/blob/master/tools/dlq-tool/dlq_report.py),
  [`topic/dlq/inspect.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/cli/src/commands/topic/dlq/inspect.sh),
  [`topic/dlq/replay.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/cli/src/commands/topic/dlq/replay.sh),
  [`tools/dlq-tool/DlqTool.java`](https://github.com/vdesabou/kafka-docker-playground/blob/master/tools/dlq-tool/DlqTool.java),
  helpers `resolve_dlq_topic` / `run_kafka_java_tool` in
  [`cli_function.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/cli/src/lib/cli_function.sh).

---

**Links**

- 🎬 Video session: [🩺 A sink is RUNNING but writes nothing](/sessions?id=🩺-a-sink-is-running-but-writes-nothing)
- 🍪 Deep dives: [`topic consume`](/deep-dive-topic-consume.md) to read the DLQ records yourself,
  [`topic produce`](/deep-dive-topic-produce.md) to write the records that fail
- 👉 Example: [`other/reprocess-dlq-messages-with-sink-connector`](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/reprocess-dlq-messages-with-sink-connector)
- 🧠 CLI reference: [playground connector diagnose](/playground%20connector%20diagnose),
  [playground topic dlq inspect](/playground%20topic%20dlq%20inspect), [playground topic dlq replay](/playground%20topic%20dlq%20replay),
  [playground connector show-lag](/playground%20connector%20show-lag), [playground connector snippets](/playground%20connector%20snippets),
  [playground connector tasks](/playground%20connector%20tasks), [playground connector topics](/playground%20connector%20topics),
  [playground connector metrics](/playground%20connector%20metrics),
  [playground connector history](/playground%20connector%20history)

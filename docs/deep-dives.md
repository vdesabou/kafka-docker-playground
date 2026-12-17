# 🍪 Deep dives

Written pages that go deep into one family of `playground` commands: the mental model, what runs under the hood, the
gotchas, a hands-on lab you can run in about 10 minutes, and recipes for reproducing support cases. When a
[🎬 Bite size session](/sessions.md) covers the same commands, watch the video for the overview and read the deep dive
to master them. Every output shown in a lab comes from a real run, and CI replays the labs every night
([`other/deep-dive-labs`](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/deep-dive-labs)): a
CLI change that makes a page wrong shows up as a failing test.

> [!TIP]
> Don't know which page to read? `playground find-command "<question or symptom>"` searches the "Recipes for support
> repros" table of every deep dive and prints the page to read next, see [🧭 Which command do I need?](/which-command.md).

> [!TIP]
> Each deep dive follows the same outline, so you can jump to the part you need: mental model first, then the commands
> with their gotchas, a hands-on lab, recipes for support repros, and a cheat sheet at the end.

## 🧩 Connectors

### 🔌 Deploy a connector: create, update, wait, validate, diff

- 📖 [Read the deep dive](/deep-dive-connector-create-or-update.md)
- 🧠 Commands: `connector create-or-update`, `wait`, `validate`, `diff`, `status`, `show-config`
- 🎬 Bite size session: [🔌 The sink fails right after it is deployed](/sessions?id=🔌-the-sink-fails-right-after-it-is-deployed)

### 🩺 A connector doesn't work: diagnose and the dead letter queue

- 📖 [Read the deep dive](/deep-dive-connector-troubleshooting.md)
- 🧠 Commands: `connector diagnose`, `topic dlq inspect`, `topic dlq replay`, `connector tasks`, `topics`, `history`, `metrics`, `restart --only-failed`
- 🎬 Bite size session: [🩺 A sink is RUNNING but writes nothing](/sessions?id=🩺-a-sink-is-running-but-writes-nothing)

### 🧭 Offsets and lag: sinks, sources, consumer groups

- 📖 [Read the deep dive](/deep-dive-offsets-and-lag.md)
- 🧠 Commands: `connector show-lag`, `connector offsets`, `consumer-group`
- 🎬 Bite size session: [⏪ The lag of a sink is stuck](/sessions?id=⏪-the-lag-of-a-sink-is-stuck)

### 🔀 Test a transform chain on a record

- 📖 [Read the deep dive](/deep-dive-connector-smt-test.md)
- 🧠 Commands: `connector smt test`
- 🎬 Bite size session: [🔀 What does this transform chain do to a record?](/sessions?id=🔀-what-does-this-transform-chain-do-to-a-record)

### 🧑‍💻 Connector plugins: versions, release notes, config keys, source code, jars

- 📖 [Read the deep dive](/deep-dive-connector-plugin.md)
- 🧠 Commands: `connector-plugin versions`, `info`, `changelog`, `config-key`, `config-diff`, `sourcecode`, `fm-versions`, `search-jar`, `dependencies`, `cve-scan`
- 🎬 Bite size session: [🧑‍💻 The source code of a connector at the customer's version](/sessions?id=🧑💻-the-source-code-of-a-connector-at-the-customers-version)

### 📈 Benchmark a connector

- 📖 [Read the deep dive](/deep-dive-connector-benchmark.md)
- 🧠 Commands: `connector benchmark`
- 🎬 Bite size session: [📈 Is version Y slower?](/sessions?id=📈-is-version-y-slower-benchmark-two-versions)

### 🌤️ Fully managed connectors (Confluent Cloud)

- 📖 [Read the deep dive](/deep-dive-fully-managed.md)
- 🧠 Commands: `connector create-or-update`, `status`, `offsets`… on Confluent Cloud
- 🎬 Bite size session: [🚚 Move to fully managed](/sessions?id=🚚-move-a-self-managed-connector-to-fully-managed), [🏗️ Terraform](/sessions?id=🏗️-deploy-a-fully-managed-connector-with-terraform)

### 🏦 Licenses: Connect workers and connectors

- 📖 [Read the deep dive](/deep-dive-licensing.md)
- 🧠 Commands: `debug clock`, `connector status`, `topic consume --topic _confluent-command`, `container set-environment-variables`, `analyze logs`

### 🅾️ Oracle CDC: LogMiner and XStream, self-managed and fully managed

- 📖 [Read the deep dive](/deep-dive-oracle-cdc.md)
- 🧠 Commands: `analyze oracle-xstream-report`, `connector oracle-cdc-xstream generate-report`, `debug`
- 🎬 Bite size session: [🅾️ Oracle XStream CDC lags or is idle](/sessions?id=🅾️-oracle-xstream-cdc-lags-or-is-idle)

## 🗃️ Topics and schemas

### 📨 Produce test data: schemas, payloads, keys, load

- 📖 [Read the deep dive](/deep-dive-topic-produce.md)
- 🧠 Commands: `topic produce`
- 🎬 Bite size session: [📨 Produce realistic test data](/sessions?id=📨-produce-realistic-test-data)

### 📥 Read a topic: deserializers, positioning, assertions

- 📖 [Read the deep dive](/deep-dive-topic-consume.md)
- 🧠 Commands: `topic consume`
- 🎬 Bite size session: [📥 Read a topic](/sessions?id=📥-read-a-topic)

### 🗂️ Topic administration: create, alter, counts, waiting

- 📖 [Read the deep dive](/deep-dive-topic-administration.md)
- 🧠 Commands: `topic create`, `alter`, `describe`, `list`, `get-number-records`, `get-offsets`, `wait-for-records`, `delete`, `reassign`, `elect-leader`, `broker config`
- 🎬 Bite size session: [🪛 A producer gets RecordTooLargeException](/sessions?id=🪛-a-producer-gets-recordtoolargeexception)

### 🖥️ Brokers and transactions: health, failures, rolling restarts, stuck read_committed consumers

- 📖 [Read the deep dive](/deep-dive-broker.md)
- 🧠 Commands: `broker health`, `describe`, `stop`, `start`, `rolling-restart`, `transactions`, `metrics`, `topic produce --transactional-id`

### 📊 Observability: Control Center, Grafana, Prometheus, which metric answers which case

- 📖 [Read the deep dive](/deep-dive-observability.md)
- 🧠 Commands: `broker metrics`, `connector metrics`, `get-jmx-metrics`, `--enable-jmx-grafana`, `--enable-control-center`

### 🔰 Schema Registry: subjects, ids, compatibility, deletion

- 📖 [Read the deep dive](/deep-dive-schema.md)
- 🧠 Commands: `schema get`, `register`, `set-compatibility`, `delete`, `derive-schema`
- 🎬 Bite size session: [🔰 Schema not found after a cleanup](/sessions?id=🔰-schema-not-found-after-a-cleanup)

## 🔍 Logs and JVM diagnostics

### 🔥 Analyze the logs you were sent: bundles, exports, clients, did the fix work? ⭐

- 📖 [Read the deep dive](/deep-dive-analyze-logs.md)
- 🧠 Commands: `analyze logs` (`--connector`, `--show-config`, `--compare`, `--json`, `--sanitize`)
- 📸 [A tour of the report](/deep-dive-analyze-logs.md?id=📸-a-tour-of-the-report), section by section
- 🐳 [With nothing installed but Docker](/deep-dive-analyze-logs.md?id=🐳-with-nothing-installed-but-docker): `ghcr.io/vdesabou/kdp-analyze-logs`, to share with a customer or a colleague
- 📊 Example reports: [support bundle](reports/logs.html), [Connect worker](reports/logs-connect.html), [many connectors](reports/logs-many-connectors.html), [non-Java clients](reports/logs-clients.html), [Kafka Streams](reports/logs-streams.html), [before / after a fix](reports/logs-compare.html), [CFK bundle](reports/cfk-bundle.html), [two CFK bundles](reports/logs-cfk-rollout.html), [CFK KRaft migration](reports/logs-cfk-kraft-migration.html)
- 🎬 Bite size sessions: [🔁 Did the fix work?](/sessions?id=🔁-did-the-fix-work-analyze-the-logs-before-and-after-it), [🕵️ A connector failed: read the logs](/sessions?id=🕵️-a-connector-failed-read-the-logs-live-or-from-a-customer-bundle)

### 📜 Read logs: live digest, waiting for a line

- 📖 [Read the deep dive](/deep-dive-container-logs.md)
- 🧠 Commands: `container logs` (`analyze logs` has its own page, above)
- 🎬 Bite size session: [🕵️ A connector failed: read the logs](/sessions?id=🕵️-a-connector-failed-read-the-logs-live-or-from-a-customer-bundle)

### 🔊 Log levels: TRACE without a restart

- 📖 [Read the deep dive](/deep-dive-log-levels.md)
- 🧠 Commands: `debug log-level`, `connector log-level`
- 🎬 Bite size session: [🧬 TRACE on a running connector](/sessions?id=🧬-trace-on-a-running-connector-without-a-restart)

### 🧵 JVM diagnostics: which collector, which analyzer

- 📖 [Read the deep dive](/deep-dive-jvm-diagnostics.md)
- 🧠 Commands: `debug thread-dump`, `heap-dump`, `flight-recorder`, `jscissors`, `resources`, `analyze thread-dump`, `gc-logs`, `flight-recorder`, `heap-dump`, `jscissors`
- 🎬 Bite size session: [🧵 thread dumps](/sessions?id=🧵-a-connector-looks-stuck-analyze-thread-dumps), [♻️ GC logs](/sessions?id=♻️-long-gc-pauses-or-a-memory-leak-analyze-gc-logs), [🛩️ flight recorder](/sessions?id=🛩️-a-slow-connector-where-does-the-task-time-go), [✂️ jscissors](/sessions?id=✂️-records-vanish-a-task-hangs-what-does-the-code-do)

### 🐞 Debugging the JVM: remote debugger, SSL / Kerberos / class loading traces, testssl, diagnostics bundle

- 📖 [Read the deep dive](/deep-dive-java-debugging.md)
- 🧠 Commands: `debug enable-remote-debugging`, `disable-remote-debugging`, `connector enable-remote-debugging`, `debug java-debug`, `testssl`, `generate-diagnostics`
- 🎬 Bite size session: [🐞 A breakpoint in a running connector](/sessions?id=🐞-a-breakpoint-in-a-running-connector-remote-debugging)

## ⚙️ Run, environments and reproductions

### 🕹️ Running examples and changing versions

- 📖 [Read the deep dive](/deep-dive-run-and-versions.md)
- 🧠 Commands: `run`, `re-run`, `update-version`, `history`
- 🎬 Bite size session: [🕹️ Run an example](/sessions?id=🕹️-run-an-example-with-the-menu-or-with-flags), [🎯 Is it fixed in a newer version?](/sessions?id=🎯-is-it-fixed-in-a-newer-version)

### 🐳 Containers: exec, cp, restart vs recreate, environment, JDK

- 📖 [Read the deep dive](/deep-dive-container-lifecycle.md)
- 🧠 Commands: `container exec`, `cp`, `restart`, `recreate`, `set-environment-variables`, `change-jdk`, `status`
- 🎬 Bite size session: [🐳 Restart or recreate?](/sessions?id=🐳-restart-or-recreate-what-a-container-keeps)

### 🔐 Secured environments: SASL, SSL, Kerberos, RBAC

- 📖 [Read the deep dive](/deep-dive-secured-environments.md)
- 🧠 Commands: `start-environment --environment …`, `run --environment …`, `rbac role-binding`
- 🎬 Bite size session: [🔐 The same example under SASL_SSL and RBAC](/sessions?id=🔐-the-same-example-under-sasl_ssl-and-rbac)

### 🌍 Replication between clusters: Replicator, MirrorMaker 2, Cluster Linking

- 📖 [Read the deep dive](/deep-dive-replication.md)
- 🧠 Commands: `start-environment --environment mdc-*`, `container exec -c connect-us|broker-europe …`, and the commands refused in an mdc environment

### ☸️ Confluent for Kubernetes: the cfk environment, support bundles

- 📖 [Read the deep dive](/deep-dive-cfk.md)
- 🧠 Commands: `run --environment cfk`, `start-environment --environment cfk|cfk-rbac`, `debug cfk generate-bundle`, `analyze logs` (CFK bundle detected)
- 🎬 Bite size session: [☸️ What is wrong in this CFK cluster?](/sessions?id=☸️-what-is-wrong-in-this-cfk-cluster) (`analyze logs` on a CFK bundle)

### 🅰️ cp-ansible: the ansible environment, the customer's inventory

- 📖 [Read the deep dive](/deep-dive-ansible.md)
- 🧠 Commands: `run --environment ansible|ansible-sasl-ssl`, `start-environment --environment ansible|ansible-sasl-ssl`, `--ansible-inventory <hosts.yml>`, and what every command does on hosts deployed by cp-ansible (journald logs, `broker stop` through systemd)

### 🔁 Day-2 operations: upgrades and changes on a running cluster (cp-ansible and CFK)

- 📖 [Read the page](/day-2-operations.md): examples with a workload running through each change (CP upgrades, a CFK operator upgrade, ZooKeeper to KRaft, SASL_SSL, RBAC, scale out, KRaft quorum), the classic mistake next to the right procedure, every `kubectl` / `helm` / `ansible-playbook` command printed as it runs
- 🧠 Commands: `ansible playbook`, `ansible inventory set`, `ansible add-host`, `ansible upgrade`, `cfk patch`, `cfk roll`, `cfk upgrade`, `cfk operator upgrade`

### 🐌 A slow or broken network, on purpose

- 📖 [Read the deep dive](/deep-dive-network-traffic.md)
- 🧠 Commands: `debug block-traffic`, `debug degrade-traffic`, `debug dns`
- 🎬 Bite size session: [🐌 A slow or broken network, on purpose](/sessions?id=🐌-a-slow-or-broken-network-on-purpose)

### 🏚 Break one TCP connection on purpose: the Zazkia proxy

- 📖 [Read the deep dive](/deep-dive-tcp-proxy.md)
- 🧠 Commands: `tcp-proxy start`, `get-connections`, `delay`, `break`, `close-connection`, `toggle-*`, `close-all-connection-with-error`, `open-ui`

### 🐿️ Flink SQL: run statements, list and cancel jobs

- 📖 [Read the deep dive](/deep-dive-flink.md)
- 🧠 Commands: `run --enable-flink`, `flink sql`, `flink list-jobs`, `flink cancel`, the same with `--environment ccloud` for Confluent Cloud statements

### 🧮 ksqlDB: pull and push queries, wait for queries, the processing log

- 📖 [Read the deep dive](/deep-dive-ksqldb.md)
- 🧠 Commands: `run --enable-ksqldb`, `ksqldb sql`, `ksqldb wait`, `ksqldb list`, `ksqldb describe`, `ksqldb metrics`

### 🛠 Reproduction models: bootstrap, check, export, import

- 📖 [Read the deep dive](/deep-dive-reproduction-models.md)
- 🧠 Commands: `repro bootstrap`, `repro check`, `repro export`, `repro import`
- 🎬 Bite size session: [🧪 The life of a reproduction model](/sessions?id=🧪-the-life-of-a-reproduction-model)

### 🔑 Credentials and the 1Password setup

- 📖 [Read the deep dive](/deep-dive-secrets.md)
- 🧠 Commands: `secrets check`, `set`, `import`, `list`, `link`, `backend`, `profile`, `env`, `scan`
- 🎬 Bite size session: [🕹️ Run an example](/sessions?id=🕹️-run-an-example-with-the-menu-or-with-flags) (`secrets set`)

### ☁️ Run the playground on an AWS EC2 instance

- 📖 [Read the deep dive](/deep-dive-ec2.md)
- 🧠 Commands: `ec2 create`, `open`, `list`, `start`, `stop`, `delete`, `sync-repro-folder`, `push-secrets`, `cloud-resources aws costs`

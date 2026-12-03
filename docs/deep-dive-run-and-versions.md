# 🍪 Deep dive: running examples and changing versions (`playground run`)

The commands that start an example and pin its versions: `playground run` turns its flags into environment variables
and runs the example script, `playground re-run` and `playground history` replay a previous run, and
`playground update-version` swaps the Confluent Platform or connector version of the running example without starting
from scratch. This is how you get the customer's exact versions, try a connector build from engineering, or bisect the
version where a behaviour changed. Takes about 15 minutes to read and run.

> [!TIP]
> 🎬 Short on time? The video session [🎯 Is it fixed in a newer version?](/sessions?id=🎯-is-it-fixed-in-a-newer-version) shows it in 4 minutes: `connector versions`, then `update-version` with `--connector-tag`, a `--connector-zip` build and `--connect-tag`, on the example that runs.
>
> The video session [🕹️ Run an example: with the menu or with flags](/sessions?id=🕹️-run-an-example-with-the-menu-or-with-flags)
> shows the menu, the main flags, `re-run` and `history`. This page goes further: what `run` does under the hood, how
> versions are resolved, what `update-version` can change without a new run, a hands-on lab and recipes for support
> repros.

| You want | Command |
| --- | --- |
| run an example with the default versions | `playground run -f <example.sh>` |
| the customer's Confluent Platform version | `--tag 7.9.1` (every component), `--connect-tag 7.9.1` (connect only) |
| the customer's connector version | `--connector-tag 10.8.4` (from Confluent Hub; `a,b` for an example with two connectors) |
| a connector build from engineering | `--connector-zip /path/to/connector.zip`, or `--connector-jar /path/to/one.jar` |
| two versions of the connector side by side (CP 8.1+, KIP-891) | `--connector-extra-version 1.7.12` (comma-separated), then `"connector.plugin.version": "1.7.12"` in the config of a connector |
| the customer's client version (Kafka Streams, java clients, librdkafka-based clients…) | `--client-version 3.7.1` (examples that build a client: `other/kafka-streams`, `other/client-*`…) |
| the same example on SASL, SSL, Kerberos, RBAC, CFK, Confluent Cloud | `--environment sasl-ssl` (connector examples only) |
| Control Center, ksqlDB, Grafana, kcat… next to it | `--enable-control-center`, `--enable-ksqldb`, `--enable-jmx-grafana`, `--enable-kcat`… |
| DEBUG / TRACE before the connector is created | `--connect-log-level "io.confluent.connect.jdbc=TRACE"` |
| the last run again, same flags | `playground re-run` (menu), or `playground history --run` (scripts) |
| what did I run, with which flags, did it pass? | `playground history --list` (`<words>` to filter, `--json`, `--last`, `--stats`) |
| what did I (or the example) do to the environment since it started? | `playground history --session` (`--json`) |
| another version, keeping the example running | `playground update-version --tag 8.2.0` / `--connect-tag` / `--connector-tag` / `--connector-zip` |
| what changed in Confluent Platform since the customer's version | `playground cp-changelog --from 8.1.4 [--component schema-registry] [--grep <symptom> \| --security]` |
| stop everything, volumes included | `playground stop` |

---

## 1. Mental model (the 3 things to remember)

1. **A run is: stop what runs, turn the flags into environment variables, `bash <example>.sh`.** `playground run`
   checks the flags (known-bad combinations fail **before** anything is stopped), stops the previous example, records
   the run, then executes the script from its folder. The flags only become environment variables of that script:

   | Flag | Variable read by the example (through `scripts/utils.sh`) |
   | --- | --- |
   | `--tag` | `TAG` (default: the `# default tag` line of `scripts/utils.sh`) |
   | `--connect-tag`, `--schema-registry-tag`, `--ksqldb-tag`, `--control-center-tag` | `CP_CONNECT_TAG`, `CP_SCHEMA_REGISTRY_TAG`, `CP_KSQL_TAG`, `CP_CONTROL_CENTER_TAG` |
   | `--connector-tag`, `--connector-zip`, `--connector-jar` | `CONNECTOR_TAG`, `CONNECTOR_ZIP`, `CONNECTOR_JAR` |
   | `--connector-extra-version` | `CONNECTOR_EXTRA_VERSION`: `scripts/utils.sh` calls `install_additional_connector_version` right after installing the plugin |
   | `--client-version` | `CLIENT_VERSION`: read by the client examples, and used by `scripts/utils.sh` as `KAFKA_CLIENT_TAG` for the java builds (`mvn -Dkafka.client.tag`). Without it, `KAFKA_CLIENT_TAG` is the `X.Y.0` matching the CP version (CP 8.2 → 4.2.0) |
   | `--enable-<x>` | `ENABLE_<X>` (docker compose profiles of the environment) |
   | `--environment` | `PLAYGROUND_ENVIRONMENT` |

   So `TAG=8.2.0 bash connect/connect-filestream-sink/filestream-sink.sh` does almost the same thing, and an example
   is plain bash you can read: everything a flag changes is visible in `scripts/utils.sh` and `environment/<env>/start.sh`.

2. **The connector comes from the example's `CONNECT_PLUGIN_PATH`, installed fresh at each run.** `utils.sh` reads
   `CONNECT_PLUGIN_PATH` in the docker compose override of the example (`/usr/share/confluent-hub-components/<owner>-<name>`),
   empties the `confluent-hub/` folder of the repository, and installs each plugin with `confluent-hub install` in a
   throw-away connect container: `latest` by default, `--connector-tag` otherwise (one version per plugin, comma
   separated, in the order of `CONNECT_PLUGIN_PATH`). `--connector-zip` installs your zip instead, `--connector-jar`
   replaces one jar of the installed plugin. The `connect` container mounts that folder. Built-in plugins
   (FileStream, the JDBC and Replicator jars of some images) have no Hub version: there is nothing to pin.

3. **The run is recorded, and everything after it replays the record.** `playground.ini` keeps the example
   (`run.test_file`), the flags (`run.array_flag_list_base64`), the environment and the full docker compose command of
   the environment (`run.docker_command`); `playground-run-history` (repository root) gets one
   `playground run -f <example> <flags>` line per run. `re-run` replays the flags, `update-version` and
   `container recreate` replay the docker compose command with other versions, `stop` replays it with
   `down -v --remove-orphans`, `repro export` reads the history for the run line of a model.

---

## 2. `playground run`: flags and what they do

```bash
# no flag: default CP version, latest connector from Confluent Hub
playground run -f "$PWD/connect/connect-jdbc-postgresql-sink/postgres-sink.sh"

# the customer's versions
playground run -f "$PWD/connect/connect-jdbc-postgresql-sink/postgres-sink.sh" --tag 7.9.1 --connector-tag 10.8.4

# connect on another CP version than the broker (an old worker on a new cluster)
playground run -f "$PWD/connect/connect-jdbc-postgresql-sink/postgres-sink.sh" --connect-tag 7.6.1

# a build from engineering
playground run -f "$PWD/connect/connect-jdbc-postgresql-sink/postgres-sink.sh" --connector-zip ~/Downloads/confluentinc-kafka-connect-jdbc-10.9.0-SNAPSHOT.zip
playground run -f "$PWD/connect/connect-jdbc-postgresql-sink/postgres-sink.sh" --connector-jar ~/Downloads/kafka-connect-jdbc-10.9.0-SNAPSHOT.jar

# same example, another security setup, with TRACE before the connector is created
playground run -f "$PWD/connect/connect-jdbc-postgresql-sink/postgres-sink.sh" --environment sasl-ssl \
  --connect-log-level "io.confluent.connect.jdbc=TRACE"
```

What the run prints, in order:

```text
⛳ Flags used are --tag=8.2.0
🏰 ran 5 time(s) before: 3 ✅ 2 ❌ · last run 2026-10-30 14:02 ❌ FAILURE in 1m12s with --tag=8.3.0
🏰 with these exact flags: 2 time(s), last run 2026-10-28 09:41 ✅ SUCCESS in 40s
⏱️ last successful run took 40s
🚀 Number of examples ran so far: 363
####################################################
🚀 Executing filestream-sink.sh in dir /…/kafka-docker-playground/connect/connect-filestream-sink
####################################################
…the example's own output…
####################################################
✅ RESULT: SUCCESS for filestream-sink.sh (took: 0min 40sec)
####################################################
```

then the connector versions (for Confluent plugins, the last 5 with their release notes, and the `connector-plugin changelog --from <yours>`
command when yours is not the latest) and status, a hint when a newer patch of the Confluent Platform version you run is published,
the links to the docs and the source code, and the 🧭 next steps (`connector diagnose`, `repro bootstrap` from this example,
another `--connector-tag`, `re-run`; with ksqlDB `ksqldb list`, `ksqldb sql`, another `--ksqldb-tag`; with Flink `flink list-jobs`).
When the example fails, the 🧑‍🚒 hints also follow what it ran: `connector diagnose` for a connector, `ksqldb list` and the
ksqldb-server error digest with ksqlDB, `flink list-jobs --state FAILED` with Flink, then `container display-error-all` and
`container logs -c connect --errors`. The Confluent Platform hint:

```text
📢 Confluent Platform 8.3.2 is published (you run 8.3.0): 185 change(s), 19 security related
📜 To see them: playground cp-changelog --from 8.3.0 --to 8.3.2 (--security for the security ones only)
🔄 To update: playground update-version --tag 8.3.2
```

| Exit code | Printed | Meaning |
| --- | --- | --- |
| 0 | `✅ RESULT: SUCCESS` | the example ran to the end |
| 111 | `⏭ RESULT: SKIPPED` | the example refused the combination itself (`exit 111` after a version guard, an unsupported `--environment`) |
| other | `🔥 RESULT: FAILURE` | the example failed; when the same example is also red in CI, its latest CI failure is shown next to yours |

Gotchas:

- **A run stops what was running**: `playground stop` of the previous example. Set
  `playground config container-kill-all-before-run true` to kill **every container** (`container kill-all`) before each
  run instead, for a clean slate each time.
- **`PLAYGROUND_ENVIRONMENT` exported in your shell is `--environment`**: a connector example runs under it and the run
  records it as `--environment <env>` (banner, history, `re-run`, run log). An explicit `--environment plaintext` wins
  over it. ccloud examples ignore it, and `--enable-flink`, `--enable-kcat`, `--enable-ksqldb`… are refused with
  `--environment ccloud` like with a ccloud example.
- **`-f` takes a path to a `.sh`**: relative paths are accepted (completed with the current folder), `@<path>` too
  (what `<tab>` completion produces). The help says "absolute": that's what the completion and the history store.
- **Bad combinations fail before anything is stopped**: `--enable-legacy-control-center` with CP 8, `--enable-kraft`
  with CP < 7.4 are errors; `--ksqldb-tag` without `--enable-ksqldb`, `--environment` on an example that starts its own
  environment are warnings.
- **Missing credentials fail early** in non-interactive runs: the variables the example needs (from `playground secrets`
  or the environment) are checked before the previous example is stopped.
- **`--environment` only applies to connector examples** that start the environment with
  `PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}`; an example that doesn't support it is skipped
  (exit 111).
- `--connector-tag` and `--connector-zip` are exclusive. `--connector-jar` combines with either: it replaces the jar of
  the installed plugin whose name contains the connector version, and warns when it can't find it.
- `--connector-extra-version 1.7.12` (CP 8.1+) installs that version in `confluent-hub/<plugin>/version-1.7.12`, a
  subfolder of the plugin folder: a separate plugin location with its own class loader, so the compose file is
  unchanged. Without `connector.plugin.version`, a connector runs the latest version installed (`--connector-tag 1.7.10
  --connector-extra-version 1.7.12` makes 1.7.12 the default one). `update-version` installs the extra versions again,
  and an example can call `install_additional_connector_version <versions> [owner/name]` itself after `source utils.sh`.
  A bare version is for the first Confluent Hub plugin of `CONNECT_PLUGIN_PATH`; `owner/name:version` for another one
  (`--connector-extra-version 1.6.3,confluentinc/kafka-connect-http:1.7.12`). `playground connector set-plugin-version
  --connector <c> --version <v>` moves one connector to a version (`latest`: removes `connector.plugin.version`); a
  version that is not installed is installed first, then connect restarts (a worker scans its plugin path only at
  startup), and `update-version` installs it again (`--no-install` refuses instead). Only a plugin that reports its version can be picked: datagen before 0.7.4
  and the SMTs of `confluentinc/connect-transforms` report none (`available versions: [undefined, undefined]` for
  `transforms.<alias>.plugin.version`). The playground layout is valid only because its `plugin.path` entry is the plugin
  folder itself (`lib/` and `version-1.7.12/` are two plugin locations); on a customer worker with
  `plugin.path=/usr/share/confluent-hub-components`, each version goes in its own folder at that level
  (`confluentinc-kafka-connect-http-1.7.12/`), never inside the folder of another version (one class loader for both).
  Without `--connector`, `set-plugin-version` applies to every connector.
- The 🏰 lines come from `playground-run-history`, read before this run is added to it: every earlier run of the
  script whatever its flags (results counted, ▫️ for runs recorded before results were kept), the last one, the runs
  of this exact command when the flags differ, and how long the last successful run took. A first run prints
  `🆕 first run of this example`. `playground history --prune` keeps one line per command, so the counts restart there.
- On macOS the run line is copied to the clipboard (`playground config clipboard false` to stop it). Like the history and the
  `⛳ Flags used are` line, it shows the `--cluster-creds` / `--cluster-schema-registry-creds` values as `'<masked>'`:
  `playground re-run` and `playground history --run` replay them.
- **Each run writes a masked run log** to share it: header (re-run command, versions, host, result), the whole output
  with passwords, api keys and tokens masked and, for a failure, the errors of the connect container. Its path is the
  last line of the run (`📄 masked log of this run …`). `--run-log-file <file>` / `--no-run-log` for one run,
  `playground config run-log false` / `run-log-folder <folder>` for all of them. The masking is best-effort: read the
  file before sharing it outside Confluent. Not written in CI.
- The examples guard unsupported versions themselves: many connector examples `exit 111` when the connector is too old
  for CP 8 (`connect_cp_version_greater_than_8` and `version_gt $CONNECTOR_TAG …` at the top of the script).

---

## 3. Replaying: `re-run`, `history`, the history file

```bash
playground re-run                      # menu with the last example and its flags preselected, 🚀 to run
playground history [s3 sink]           # picker over playground-run-history (✅ ❌ + date, preview), the line is editable before it runs
playground history --list [s3 sink]    # the same, printed: command, then result · date · duration · branch · number of runs
playground history 369368 --last       # the most recent command matching the words, for a script (the last run without words)
playground history 369368 --run        # run it, without picker nor edit prompt
playground history --json --limit 5    # command, script, path, exists, date, result, duration_seconds, branch, runs
playground history --stats             # most run examples, --tag / --connector-tag / --environment, results
playground history --session           # what was done to the environment since it started (kills, faults, updates, produce)
playground history --prune             # one line per command, runs of deleted scripts removed (.bak kept)
playground state get run.test_file     # the example of the last run
```

Gotchas:

- In the editable line of `history`, tab completes the flags and their values like your shell does (it asks
  `playground __complete`), and file names.
- **`re-run` and the `history` picker are interactive** (fzf menu, editable prompt): they need a terminal. In a script
  or an agent, use `playground history --list` / `--json` / `--last` / `--run`.
- Each line of `playground-run-history` ends with a comment that `eval` ignores:
  `# date=2026-10-30T15:20:05 branch=master tag=8.4.1 result=SUCCESS duration=192` (`tag` is the Confluent Platform
  version of the run, `--tag` or the default one, read by `remove-cp-docker-images --older-than` as its last use;
  `result` and `duration`, in seconds, are added when the run ends: `SUCCESS`, `FAILURE`, `SKIPPED` for exit 111, `INTERRUPTED` for ctrl-c; a run that was cut before
  the example started has none). Lines written by older versions have no comment: ▫️ in the picker, `null` in `--json`.
- **`re-run` replays the flags, not the versions resolved by the last run**: without `--connector-tag`, it installs
  the latest connector of today again, not the one installed last time. Pin the version with a flag to replay exactly.
- The history keeps every run as a shell-quoted line (`eval` replays it, paths with spaces included), without the
  credentials: `--cluster-creds` and `--cluster-schema-registry-creds` are written as `'<masked>'`. `history` puts them
  back from `playground.ini` when the run used the cluster saved there, otherwise replace `'<masked>'` in the editable
  line. Lines written before that may still hold them: it's a local file, don't share it as is.
- `history` hides the runs whose script no longer exists (renamed repro model, removed worktree) and prints how many
  (`--all` shows them with 🗑️). `--prune` rewrites the file without them, one line per command: the number of runs and
  the `--stats` of the older runs are lost, the previous file is kept as `playground-run-history.bak`.
- `run.test_file` is only updated once the run really starts: cancelling the menu or a bad combination keeps the
  previous example as the current one.

---

## 4. `update-version`: another version, same example

```bash
playground update-version --tag 8.2.0                                # every CP component
playground update-version --connect-tag 7.9.1                        # only connect
playground update-version --connector-tag 10.8.4                     # the connector (a,b for two connectors)
playground update-version --connector-zip ~/Downloads/connector.zip  # a build
playground update-version                                            # menu, with the versions running now
```

How it works:

| Flag | What happens |
| --- | --- |
| `--tag` / `--connect-tag` | the docker compose command of the run is replayed (`container recreate --ignore-current-versions`): only the containers whose image changes are recreated. With `--connect-tag` alone, the other components keep their running version (`Container connect Recreate`, done in about 15 s). A flag equal to the running version is ignored (`--tag=8.4.1 is same as current tag, ignoring...`) |
| `--connector-tag` / `--connector-zip` / `--connector-jar` | the plugin is installed again in `confluent-hub/` (the compose override of the example tells which), then `connect` is restarted and `playground connector versions` prints what's loaded |

Gotchas:

- **The example's script is not run again**: topics, data and connectors stay as they are, only the containers change.
  That's what makes it a bisect tool, and also its limit: a connector config that depends on the version, or data that
  the script creates, is not redone. When in doubt, `playground run` with the new flags.
- **The current versions are read from the running `broker` and `connect` containers**: the example must be up.
- A recreated container loses what was done inside it (`container change-jdk`, files you copied, network rules): see
  the [containers deep dive](/deep-dive-container-lifecycle.md).
- `update-version` doesn't update `playground.ini`'s flags: a `re-run` afterwards goes back to the flags of the last
  `playground run` (`update-version` writes nothing to `playground.ini` nor to `playground-run-history`).
- Built-in plugins (FileStream) have no connector version to pick: the connector entries of the menu are hidden for
  them.

---

## 5. Hands-on lab (≈15 min)

**Step 1: an older CP version**

```bash
playground run -f "$PWD/connect/connect-filestream-sink/filestream-sink.sh" --tag 8.2.0
# ⛳ Flags used are --tag=8.2.0
# ✅ RESULT: SUCCESS for filestream-sink.sh (took: 0min 40sec)
playground status
# connect              Up 41 seconds   confluentinc/cp-server-connect:8.2.0
# broker               Up 41 seconds   confluentinc/cp-server:8.2.0
```

**Step 2: what was recorded**

```bash
tail -1 playground-run-history
# playground run -f /…/connect/connect-filestream-sink/filestream-sink.sh --tag=8.2.0 # date=2026-10-23T12:59:36 branch=master tag=8.2.0 result=SUCCESS duration=40
#                                                                                       ^ absolute path, flags as --flag=value, then a comment eval ignores
playground state get run.test_file
# …/connect/connect-filestream-sink/filestream-sink.sh
```

**Step 3: connect only, on another version**

```bash
playground update-version --connect-tag 8.3.2
# ✨ Loading new version(s) based on flags ⛳ --connect-tag=8.3.2
# 💣 Detected confluent version change, restarting containers
#  Container connect Recreate … Container connect Recreated            <- connect only, about 15 s
playground status
# broker … confluentinc/cp-server:8.2.0   connect … confluentinc/cp-server-connect:8.3.2   schema-registry … 8.2.0
playground connector status
# filestream-sink   ✅ RUNNING  0:🟢 RUNNING
```

**Step 4: every component**

```bash
playground update-version --tag 8.3.2
playground status
# broker … confluentinc/cp-server:8.3.2   (every component on 8.3.2)
playground update-version --tag 8.3.2
# ❗ --tag=8.3.2 is same as current tag, ignoring...
```

**Step 5: a log level set before the connector, by the run**

```bash
playground run -f "$PWD/connect/connect-filestream-sink/filestream-sink.sh" --connect-log-level "org.apache.kafka.connect.file=TRACE"
playground debug log-level get --package org.apache.kafka.connect.file
# {"level":"TRACE","last_modified":1792760406486}        <- set by the run, before the example created its connector
playground container logs -c connect --grep "Writing line to" --no-follow --tail 50
# [2026-10-23 13:00:16,554] TRACE [filestream-sink|task-0] Writing line to /tmp/output.json: {website=…, name=Bailey_Welch, …}
# … one line per record the example produced
```

**Step 6: replay the last run from a script**

```bash
playground history --run                 # or: eval "$(tail -1 playground-run-history)"
# 🏰 playground run -f /…/connect/connect-filestream-sink/filestream-sink.sh --connect-log-level=org.apache.kafka.connect.file=TRACE
# ⛳ Flags used are --connect-log-level=org.apache.kafka.connect.file=TRACE        <- the same run, flags included
```

```bash
playground stop
```

---

## 6. Recipes for support repros

| Customer situation | Command |
| --- | --- |
| "we run CP 7.9.1 and connector 10.8.4" | `playground run -f <example> --tag 7.9.1 --connector-tag 10.8.4` |
| "our Connect cluster is older than our brokers" | `--connect-tag <their connect version>` (and `--tag` for the brokers) |
| "our Kafka Streams app runs 3.7.1 against CP 8.2" | `playground run -f "$PWD/other/kafka-streams/count.sh" --tag 8.2.0 --client-version 3.7.1`: the client version is not tied to the brokers, patch versions included |
| "is it fixed in the latest connector?" | run with their version, reproduce, then `playground update-version --connector-tag <newer>` and check again |
| "is this Schema Registry / ksqlDB / Kafka bug fixed after our CP version? which patch bumped Netty?" | `playground cp-changelog --from <their version> --component schema-registry --grep <symptom>` (or `--security`), then `update-version --tag <the version with the fix>` to check. The feeds only cover the community components (no Confluent Server, Control Center) and list commit titles, without CVE ids |
| "which version broke it?" | keep the example running, `update-version --connector-tag` (or `--tag`) on each candidate: a bisect without re-running the scenario |
| "can we run two versions of the connector and upgrade one connector at a time?" | `--connector-extra-version <the other version>` (CP 8.1+), then `playground connector set-plugin-version --connector <c> --version <v>` per connector; `playground connector status` shows the version each connector and task runs. Example: `connect/connect-plugin-versions/http_plugin_versions.sh` |
| "engineering sent a SNAPSHOT build" | `--connector-zip <zip>` (whole plugin) or `--connector-jar <jar>` (one jar of the installed plugin) |
| "it only fails with SASL_SSL / mTLS / Kerberos" | `--environment sasl-ssl` / `2way-ssl` / `kerberos` on the same example |
| "logs from the very start of the connector" | `--connect-log-level "<package>=TRACE"` (set before the example creates its connector) |
| "the example is skipped" | `⏭ RESULT: SKIPPED`: read the top of the script, a version guard refused the combination (`exit 111`) |
| "send engineering what I ran and what failed" | the `📄 masked log of this run` printed at the end of the run: versions, re-run command, whole output, connect errors, secrets masked |
| "does it fail in CI too?" | `playground get-ci-result --test <folder> --logs`: tail and digest of each failing script, plus an HTML report (known causes, last lines, every record, links to the issue and the job) in `/tmp/playground-ci-result` |

In a repro model, write the versions in the run line you share (`playground repro export` takes it from
`playground-run-history`), so the next person reproduces with the same ones.

---

## 7. Cheat sheet

```bash
playground run -f <example.sh> [--tag X] [--connect-tag X] [--connector-tag A[,B]] [--connector-zip zip] [--connector-jar jar] [--connector-extra-version A[,B]] [--client-version X] \
  [--environment sasl-ssl|2way-ssl|kerberos|rbac-sasl-plain|cfk|ccloud|…] [--enable-control-center] [--enable-jmx-grafana] [--enable-kcat] \
  [--connect-log-level "<pkg>=TRACE,…"] [-o]
playground re-run                    # menu, last example and flags
playground history [words]           # picker over playground-run-history (--list, --json, --last, --run, --stats, --prune)
playground update-version [--tag X | --connect-tag X | --connector-tag A[,B] | --connector-zip zip | --connector-jar jar]
playground stop                      # down -v: containers and volumes
playground cp-changelog --from X [--to Y] [--component kafka|schema-registry|ksqldb|rest-proxy|common] [--grep re | --security] [--json]
```

- A run = check flags, stop the previous example, flags → environment variables, `bash <example>.sh`.
- The connector is installed at each run from the example's `CONNECT_PLUGIN_PATH`: latest unless pinned.
- `playground.ini` + `playground-run-history` record the run; `re-run`, `update-version`, `recreate`, `stop` replay it.
- `update-version` changes containers, not the scenario: the script is not run again.
- Exit codes: 0 success, 111 skipped, anything else failure.
- Each run writes a masked, shareable run log (`--run-log-file`, `--no-run-log`, `playground config run-log`).
- Sources: [`commands/run.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/cli/src/commands/run.sh),
  [`commands/re-run.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/cli/src/commands/re-run.sh),
  [`commands/update-version.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/cli/src/commands/update-version.sh),
  [`commands/stop.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/cli/src/commands/stop.sh),
  connector installation in [`scripts/utils.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/utils.sh).

---

**Links**

- 🎬 Video sessions: [🎯 Is it fixed in a newer version?](/sessions?id=🎯-is-it-fixed-in-a-newer-version), [🕹️ Run an example: with the menu or with flags](/sessions?id=🕹️-run-an-example-with-the-menu-or-with-flags)
- 🍪 Deep dives: [containers](/deep-dive-container-lifecycle.md) (what a recreation loses),
  [log levels](/deep-dive-log-levels.md) (`--connect-log-level`), [reproduction models](/deep-dive-reproduction-models.md)
  (the run line of a model)
- 📚 [Start an example](/how-to-use?id=🏎️-start-an-example) in How to Use
- 🧠 CLI reference: [playground run](/playground%20run), [playground re-run](/playground%20re-run),
  [playground update-version](/playground%20update-version), [playground cp-changelog](/playground%20cp-changelog), [playground history](/playground%20history),
  [playground stop](/playground%20stop)

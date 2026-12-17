# 🍪 Deep dive: licenses of Connect workers and connectors

Why a connector that ran fine yesterday is `FAILED` with `Error validating license` today, why deleting
`_confluent-command` "fixes" it for a month, and why a FileStream connector suddenly needs a license after an upgrade.
This page explains who checks a license and when, where the license properties of a connector come from, what is
stored in `_confluent-command`, and how to reproduce each failure in the playground, with the exact error lines. Takes
about 20 minutes to read and run.

> [!TIP]
> To reproduce a customer case, start from the example
> [`other/connect-license`](https://github.com/vdesabou/kafka-docker-playground/tree/master/other/connect-license): one
> script per failure (expired trial, a connector `confluent.*` key, unreachable license topic, invalid key), ready for
> `playground repro bootstrap -f other/connect-license/<script>.sh`.

| You want | Command |
| --- | --- |
| the license failure of a connector, and what to do | `playground connector diagnose --connector <c>` (🏦 next step) |
| the license errors of a customer log bundle | `playground analyze logs -f <bundle.zip>` (📜 known causes) |
| the license stored in the cluster (trial or not, expiry) | `playground topic consume --topic _confluent-command` (decode the JWT, [step 3](/deep-dive-licensing?id=_4-hands-on-lab-≈15-min)) |
| a trial that has expired | `playground debug clock --container connect --offset +31d`, then `playground connector restart --connector <c>` |
| a license key on the worker | `playground container set-environment-variables -c connect --env "CONNECT_CONFLUENT_LICENSE: <key>"` |
| a connector config sent as is (no security added to `confluent.topic.*`) | `playground connector create-or-update -c <c> --skip-automatic-connector-config << EOF … EOF` |
| a trial at all (not the developer license) | `playground run -f <example> --enable-multiple-brokers` (3 brokers) |

---

## 1. Mental model (the 4 things to remember)

1. **Two checks: the worker's and the connector's.** Since **CP 8.1**, the Confluent Enterprise worker
   (`cp-server-connect`) checks a license **before it starts any connector**, community ones included (FileStream,
   JDBC…): `WorkerConnector` calls `ConnectWorkerLicenseManager` and the connector fails if it throws. Replicator is the
   only connector left out of that check. A licensed (premium / commercial) connector also checks its own license when
   it starts, as it did before. CP 8.0 runs the same worker check but does not enforce it: it logs a `WARN` and starts
   the connector. CP 7.x has no worker check. The community worker (`cp-kafka-connect`, Apache Kafka) has no worker
   check, and is not where licensed connectors are meant to run.

   | Worker | Community connector, expired or no license | Licensed connector, expired or no license |
   | --- | --- | --- |
   | `cp-server-connect` 8.1+ | ❌ `Error validating license` (worker check) | ❌ (worker check, then its own) |
   | `cp-server-connect` 8.0.x | ✅ runs, `WARN … Expired TRIAL or Enterprise license for CP Subscription license: Trial license for Confluent Enterprise expired on <date>.` | ❌ (its own check) |
   | `cp-server-connect` 7.x | ✅ runs (no worker check) | ❌ (its own check) |
   | `cp-kafka-connect` (community) | ✅ runs | not supported |

2. **The license properties of a connector come from the worker, all or nothing.** At start, the worker injects its
   `confluent.license`, `confluent.topic` and `confluent.topic.*` into the config of the connector
   (`Injecting Confluent license properties into connector '<c>'`). By default `confluent.topic.bootstrap.servers` is
   the `bootstrap.servers` of the worker and the security is the worker's, so most workers need nothing more than
   `confluent.license` (and `confluent.topic.replication.factor` on a cluster of fewer than 3 brokers). **If the
   connector config has a single `confluent.license` or `confluent.topic*` key, even `"confluent.license": ""`, the
   worker injects nothing** and the connector must set them all, bootstrap servers and security included. The injected
   values are not in `connector show-config`: they only exist in the running connector.

3. **The license lives in `_confluent-command`.** A compacted topic with one partition, shared by the brokers, the
   workers and Control Center. The license is a record with key `CONFLUENT_LICENSE` whose value holds a JWT. When no
   component has a key, the first one that needs a license stores a **30-day trial** there, and everyone uses it until
   it expires: `Stored License has expired. Please install a valid license.` Deleting the topic removes the trial, and
   the next start stores a new one: that is why "delete `_confluent-command`" works for a month and then the error comes
   back. A cluster with a single broker gets the **developer license** instead (`License for single cluster, single
   node` in the broker log), which never expires: no trial, no expiry. A key that is set but invalid fails the check,
   the trial is not used as a fallback.

4. **The check runs when a connector starts, and only then.** Create, restart, rebalance, worker restart: each
   connector start is a check. A connector that runs is not stopped when its license expires, and when it fails at its
   next start its **tasks can keep running**: `connector status` shows `❌ FAILED 0:🟢 RUNNING`. The license problem
   then shows up days after the expiry, at the next rolling restart or upgrade.

---

## 2. The errors, and what they mean

What `connector status` (and `connector diagnose`, `container logs --errors`, `analyze logs`) shows, from the runs of the
[lab](/deep-dive-licensing?id=_4-hands-on-lab-≈15-min) on CP 8.4.1:

| Error (Stack Trace column of `connector status`) | Cause | Fix |
| --- | --- | --- |
| `ConnectException: Error validating license` / `Caused by: io.confluent.license.ExpiredLicensesException: Stored License has expired. Please install a valid license.` | the license of `_confluent-command` has expired: the 30-day trial when no key was ever set | set a key (`confluent.license` on the worker, or in Control Center), restart the connector |
| `ConnectException: Error validating license` / `Caused by: io.confluent.license.InvalidLicenseException: Supplied license is invalid. License does not match expected form.` | the key set is not a license key (a placeholder, a truncated copy, an unresolved `${…}`) | fix `confluent.license` (worker and connector) |
| `ConfigException: Missing required configuration "confluent.topic.bootstrap.servers" which has no default value.` | the connector sets one `confluent.license` / `confluent.topic*` key, so the worker injects none of its license properties | remove all of them from the connector, or set them all (bootstrap servers and security) |
| `ConnectException: Unexpected exception while validating license` / `TimeoutException: License topic could not be created` / `Timed out waiting for a node assignment. Call: createTopics` (after about 3 minutes) | the license manager cannot reach the cluster of `confluent.topic.bootstrap.servers`: wrong address, or **no security settings on a secured cluster** (the broker logs `Failed authentication … Unexpected Kafka request of type METADATA during SASL handshake.`) | `confluent.topic.security.protocol`, `confluent.topic.sasl.*` / `confluent.topic.ssl.*`, or remove the connector's `confluent.topic.*` keys to inherit the worker's |
| `Invalid value io.confluent.connect.utils.licensing.LicenseValidator$Failure: Could not verify 'eyJ…' for configuration confluent.license` | a licensed connector refuses the key: often the new Confluent Enterprise key on a Confluent Platform older than its minimum patch | see [📜 License cannot be verified](/deep-dive-analyze-logs.md) (`analyze logs` decodes the key); not replayed here |

`connector diagnose` turns the first four into a 🏦 next step, and `analyze logs` / `container logs --errors` list them as
📜 known causes (`License error`, `License topic not configured or not reachable`), with a link to this page.

> [!WARNING]
> The `InvalidLicenseException` record quotes the key it refused (`… but was 1.): not-a-license`): a customer log with
> a real key in it holds that key. Treat the logs as you would treat the key.

---

## 3. Reproducing it in the playground: the gotchas

- **One broker = no trial.** The default environments have one broker, which gets the developer license: nothing
  expires. Every trial scenario needs `--enable-multiple-brokers` (`ENABLE_KAFKA_NODES=true`): the brokers log
  `Trial license for Confluent Enterprise expires in 30 days on <date>.`
- **Expire the trial with `debug clock`, not by waiting.** `playground debug clock --container connect --offset +31d`
  moves the clock of the worker only. The brokers keep the real time and refuse records from 31 days in the future
  (`InvalidTimestampException`), so set `log.message.timestamp.after.max.ms` first:
  `playground broker config set --key log.message.timestamp.after.max.ms --value 9223372036854775807`. Back to real
  time: `--reset` (the trial stored meanwhile was written in the future: delete `_confluent-command` to start from a
  trial of today).
- **The environments already set the license topic on the worker.** `CONNECT_CONFLUENT_TOPIC_BOOTSTRAP_SERVERS` (and the
  security, and `CONNECT_CONFLUENT_TOPIC_REPLICATION_FACTOR` on plaintext) are in the compose file of each environment
  since the CP 8.1 upgrade. To reproduce a worker without them, override the variables in the docker compose override
  of the repro (or `container set-environment-variables`).
- **`connector create-or-update` completes `confluent.topic.*` for you.** When a connector sets
  `confluent.topic.bootstrap.servers`, the CLI adds the security of the environment to `confluent.topic.*` (so that the
  examples run in every environment). To reproduce "the connector sets the bootstrap servers but not the security",
  send the config as is with `--skip-automatic-connector-config`. And a customer config pasted to `create-or-update`
  loses its `confluent.license` value (never run a repro with a customer key).
- **`connector validate` does not see the license properties.** A config with `"confluent.license": ""` is
  `connector config is valid`, and fails when it starts.
- **`container set-environment-variables` takes `NAME: value`**, not `NAME=value`:
  `--env "CONNECT_CONFLUENT_LICENSE: <key>"`. `--restore-original-values` removes them.
- **`_confluent-command` comes back as soon as it is deleted** (`topic _confluent-command is back`): the brokers and the
  worker create it again. Deleting it still removes the license record.

---

## 4. Hands-on lab (≈15 min)

```bash
playground run -f connect/connect-filestream-sink/filestream-sink.sh --enable-multiple-brokers
```

3 brokers, so that the cluster gets a trial and not the developer license. The example creates `filestream-sink`, a
community connector: no licensed plugin is needed, the worker check is enough.

**Step 1: the brokers start a 30-day trial**

```bash
playground container logs -c broker --grep "LicenseNotificationManager" --no-follow
# [2026-12-17 09:36:41,447] INFO Trial license for Confluent Enterprise expires in 30 days on 2027-01-16. (io.confluent.license.LicenseNotificationManager)
```

With a single broker, the line is `License for single cluster, single node`: the developer license.

**Step 2: the worker checks a license before starting a community connector**

```bash
playground container logs -c connect --grep "Injecting Confluent license properties" --no-follow
# INFO [filestream-sink|worker] Injecting Confluent license properties into connector 'filestream-sink' (org.apache.kafka.connect.runtime.WorkerConfigDecorator:413)
playground container logs -c connect --grep "Validating Confluent License" --no-follow
# INFO [filestream-sink|worker] Validating Confluent License (org.apache.kafka.connect.runtime.licensing.ConnectWorkerLicenseManager:271)
playground connector show-config --connector filestream-sink
# no confluent.* key: the injected properties are not part of the config of the connector
```

**Step 3: the trial is a record of `_confluent-command`**

```bash
playground topic consume --topic _confluent-command --max-messages 50 2> /dev/null \
  | LC_ALL=C grep -ao 'eyJ[A-Za-z0-9_-]*\.eyJ[A-Za-z0-9_-]*' | tail -1 | cut -d. -f2 | tr '_-' '/+' \
  | { read -r p; while [ $(( ${#p} % 4 )) -ne 0 ]; do p="$p="; done; echo "$p" | base64 -d; }; echo
# {"iss":"Confluent","aud":"trial","exp":1800092202,"jti":"…","iat":1797500201,"nbf":1797500081,"sub":"Confluent Enterprise","monitoring":true,"licenseType":"trial"}
```

The record has key `CONFLUENT_LICENSE` and a JWT in its (binary) value: `exp` is the expiry, in seconds since the epoch
(`date -r 1800092202` on macOS, `date -d @1800092202` on Linux).

**Step 4: 31 days later, the trial has expired**

```bash
playground broker config set --key log.message.timestamp.after.max.ms --value 9223372036854775807
playground debug clock --container connect --offset +31d
# 🕰️ connect: 2027-01-17 09:37:30 UTC (real 2026-12-17 09:37:30 UTC, offset +31d)
playground connector wait --connector filestream-sink --state FAILED --max-wait 180
playground connector status --connector filestream-sink
# filestream-sink   ❌ FAILED   0:🟢 RUNNING   connector: org.apache.kafka.connect.errors.ConnectException: Error validating license
#         at org.apache.kafka.connect.runtime.licensing.ConnectWorkerLicenseManager.registerOrValidateWorkerLicense(ConnectWorkerLicenseManager.java:307)
#         at org.apache.kafka.connect.runtime.WorkerConnector.doStart(WorkerConnector.java:228)
# Caused by: io.confluent.license.ExpiredLicensesException: Stored License has expired. Please install a valid license.
playground container logs -c connect --errors
# 🔴 ERROR x1 … WorkerConnector{id=filestream-sink} Error while starting connector
#     org.apache.kafka.connect.errors.ConnectException: Error validating license
#     Caused by: io.confluent.license.ExpiredLicensesException: Stored License has expired. Please install a valid license.
```

The worker restarted with the new clock, so the connector started again and failed its check. Its task still runs:
`❌ FAILED 0:🟢 RUNNING`.

**Step 5: deleting the topic "fixes" it, with a new 30-day trial**

```bash
playground topic delete --topic _confluent-command
playground connector restart --connector filestream-sink
playground connector wait --connector filestream-sink --max-wait 180
# ✅ connector filestream-sink is RUNNING (1 task(s))
# step 3 again: a new "licenseType":"trial", whose exp is 31 days after the first one
```

Each deletion starts a new trial, which expires 30 days later: not a fix.

**Step 6: back to real time**

```bash
playground debug clock --container connect --reset
# 🕰️ connect: real time (…), no fake clock
playground topic delete --topic _confluent-command   # the trial of step 5 was written 31 days in the future
playground connector restart --connector filestream-sink
```

**Step 7: one `confluent.*` key in a connector turns the injection off**

```bash
playground connector validate --connector filestream-sink2 << 'EOF'
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "filestream",
     "file": "/tmp/output2.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.license": ""
}
EOF
# ✅ connector config is valid !
```

The same config with `create-or-update`:

```bash
playground connector status --connector filestream-sink2
# filestream-sink2   ❌ FAILED   🤔 N/A   connector: org.apache.kafka.common.config.ConfigException: Missing required configuration "confluent.topic.bootstrap.servers" which has no default value.
```

With `"confluent.topic.bootstrap.servers": "broker:9092"` added to the config, it is `✅ RUNNING 0:🟢 RUNNING`
(plaintext: no security to add).

**Step 8: a license topic the worker cannot reach fails after about 3 minutes**

`filestream-sink3` with `"confluent.topic.bootstrap.servers": "broker:19092"` (no listener on that port):

```bash
playground connector wait --connector filestream-sink3 --state FAILED --max-wait 400
playground connector status --connector filestream-sink3
# filestream-sink3   ❌ FAILED   🤔 N/A   connector: org.apache.kafka.connect.errors.ConnectException: Unexpected exception while validating license
# Caused by: org.apache.kafka.common.errors.TimeoutException: License topic could not be created
# Caused by: org.apache.kafka.common.errors.TimeoutException: Timed out waiting for a node assignment. Call: createTopics
```

The same failure, after the same 3 minutes, on `sasl-plain` with `"confluent.topic.bootstrap.servers": "broker:9092"`
and no `confluent.topic.security.protocol` (sent with `--skip-automatic-connector-config`): the license manager
(`<connector>-license-manager` client) speaks plaintext to a SASL listener, `Node -1 disconnected` in a loop.

**Step 9: a key that is not valid fails every connector, the trial is not used**

```bash
playground container set-environment-variables -c connect --env "CONNECT_CONFLUENT_LICENSE: not-a-license"
playground connector wait --connector filestream-sink --state FAILED --max-wait 180
playground connector status --connector filestream-sink
# filestream-sink   ❌ FAILED   0:🟢 RUNNING   connector: org.apache.kafka.connect.errors.ConnectException: Error validating license
# Caused by: io.confluent.license.InvalidLicenseException: Supplied license is invalid. License does not match expected form.
playground container set-environment-variables -c connect --restore-original-values
```

The trial of `_confluent-command` is still valid: a key that is set and wrong wins over it.

---

## 5. Recipes for support repros

| Customer symptom | Command |
| --- | --- |
| "Stored License has expired" on every connector, it comes back after deleting `_confluent-command` | `playground run -f other/connect-license/trial-expired.sh` (3 brokers, `debug clock --offset +31d`): the expired trial, no key was ever set; `playground repro bootstrap -f other/connect-license/trial-expired.sh` for the model |
| "after the upgrade to CP 8.1, a FileStream / JDBC / community connector needs a license" | `playground run -f <example> --tag 8.1.0 --enable-multiple-brokers` and `playground container logs -c connect --grep "Validating Confluent License" --no-follow`: the worker check; with `--tag 8.0.1` the same expired trial is only a `WARN` and the connector runs |
| "Missing required configuration confluent.topic.bootstrap.servers" | `playground run -f other/connect-license/connector-license-properties.sh`, or `playground connector create-or-update -c <c>` with the customer config: one `confluent.license` / `confluent.topic*` key turns the injection of the worker off |
| "Timed out waiting for a node assignment", "License topic could not be created" (secured cluster) | `playground run -f other/connect-license/license-topic-unreachable.sh --environment sasl-plain`: `confluent.topic.bootstrap.servers` without `confluent.topic.security.protocol`, sent with `connector create-or-update --skip-automatic-connector-config` |
| "the connector is FAILED but data still flows" | `playground connector status --connector <c>`: `❌ FAILED 0:🟢 RUNNING`, the license check failed when the connector restarted, the task did not stop |
| "Supplied license is invalid", "License does not match expected form" | `playground run -f other/connect-license/invalid-license-key.sh` (`INVALID_LICENSE_VALUE=<value>`), or `playground container set-environment-variables -c connect --env "CONNECT_CONFLUENT_LICENSE: <value>"`: a placeholder, a truncated key, a `${…}` that did not resolve |
| "Could not verify 'eyJ…' for configuration confluent.license" | `playground analyze logs -f <bundle>` decodes the key (📜 License cannot be verified), see the [analyze logs deep dive](/deep-dive-analyze-logs.md) |
| "which license is in `_confluent-command`, when does it expire?" | `playground topic consume --topic _confluent-command` and decode the JWT ([step 3](/deep-dive-licensing?id=_4-hands-on-lab-≈15-min)): `licenseType`, `exp` |
| a customer log bundle full of license errors | `playground analyze logs -f <bundle.zip>`: 📜 known causes, the first one in the timeline |

---

## 6. Cheat sheet

```bash
playground run -f <example> --enable-multiple-brokers          # 3 brokers: a trial, not the developer license
playground container logs -c broker --grep "LicenseNotificationManager" --no-follow
playground container logs -c connect --grep "Validating Confluent License" --no-follow
playground topic consume --topic _confluent-command            # key CONFLUENT_LICENSE, a JWT in the value
playground broker config set --key log.message.timestamp.after.max.ms --value 9223372036854775807
playground debug clock --container connect --offset +31d       # --reset to go back
playground container set-environment-variables -c connect --env "CONNECT_CONFLUENT_LICENSE: <key>"   # --restore-original-values
playground connector create-or-update -c <c> --skip-automatic-connector-config << EOF … EOF
playground connector diagnose --connector <c>                  # 🏦 next step
playground analyze logs -f <bundle.zip>                        # 📜 known causes
```

- CP 8.1+ `cp-server-connect`: every connector (but Replicator) needs a license, checked at each start.
- The worker injects `confluent.license` / `confluent.topic*` into connectors that set none of them.
- No key: a 30-day trial in `_confluent-command` (3 brokers in the playground), the developer license with 1 broker.
- Deleting `_confluent-command` = a new trial, not a fix. A wrong key does not fall back to the trial.
- Sources: `add_connector_config_based_on_environment` in
  [`cli_function.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/cli/src/lib/cli_function.sh),
  the lab [`licensing.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/other/deep-dive-labs/licensing.sh).

---

**Links**

- 📖 Confluent docs: [License for self-managed connectors](https://docs.confluent.io/platform/current/connect/license.html)
  (centralized license in the Connect worker, `confluent.topic.*`, ACLs of `_confluent-command`),
  [Manage Confluent Platform licenses](https://docs.confluent.io/platform/current/installation/license.html)
- 🍪 Deep dives: [`analyze logs`](/deep-dive-analyze-logs.md) (📜 License cannot be verified, the decoded key),
  [`connector diagnose` and the dead letter queue](/deep-dive-connector-troubleshooting.md),
  [Secured environments](/deep-dive-secured-environments.md), [Running examples and changing versions](/deep-dive-run-and-versions.md)
- 🧠 CLI reference: [playground debug clock](/playground%20debug%20clock),
  [playground container set-environment-variables](/playground%20container%20set-environment-variables),
  [playground connector create-or-update](/playground%20connector%20create-or-update)

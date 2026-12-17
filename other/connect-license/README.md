# Licenses of Connect workers and connectors

## Objective

Reproduce the license failures of self-managed connectors, one per script, with the exact error lines: a starting point
for a reproduction model (`playground repro bootstrap -f <script>`).

Since **CP 8.1**, the Confluent Enterprise worker (`cp-server-connect`) checks a license before starting **any**
connector, community ones included (FileStream, JDBC…), so these scripts only need the FileStream connector. CP 8.0 runs
the same check but only logs a `WARN`, CP 7.x has no worker check: the scripts are skipped (`exit 111`) before 8.1.

The mental model (who checks, when, the properties injected by the worker, the trial in `_confluent-command`) and the
gotchas are in the [licensing deep dive](https://kafka-docker-playground.io/#/deep-dive-licensing). See also
[License for self-managed connectors](https://docs.confluent.io/platform/current/connect/license.html).

| Script | Customer symptom | Error (Stack Trace of `playground connector status`) |
| --- | --- | --- |
| `trial-expired.sh` | every connector fails, it comes back a month after deleting `_confluent-command` | `Error validating license` / `ExpiredLicensesException: Stored License has expired. Please install a valid license.` |
| `connector-license-properties.sh` | a connector config with `"confluent.license": ""` (or one `confluent.topic.*` key) fails after the upgrade to 8.1 | `ConfigException: Missing required configuration "confluent.topic.bootstrap.servers" which has no default value.` |
| `license-topic-unreachable.sh` | the license topic is on a wrong address, or without security on a secured cluster | after about 3 minutes: `Unexpected exception while validating license` / `License topic could not be created` / `Timed out waiting for a node assignment. Call: createTopics` |
| `invalid-license-key.sh` | the worker is given something that is not a license key | `Error validating license` / `InvalidLicenseException: Supplied license is invalid. License does not match expected form.` |

## How to run

```bash
playground run -f trial-expired.sh
playground run -f connector-license-properties.sh
playground run -f invalid-license-key.sh
playground run -f license-topic-unreachable.sh                              # wrong address (plaintext)
playground run -f license-topic-unreachable.sh --environment sasl-plain     # right address, no security
```

- `trial-expired.sh` starts **3 brokers**: a single broker gets the developer license (`License for single cluster,
  single node` in the broker log), which never expires, so there is no trial to expire. It takes about 2 minutes.
- `license-topic-unreachable.sh` waits for the license manager to give up: about 3 minutes, 4 in total. The other two
  take less than a minute.
- `invalid-license-key.sh` takes the value of `INVALID_LICENSE_VALUE` (default `not-a-license`), set on the worker by
  `docker-compose.plaintext.invalid-license.yml`.

## What the scripts do

### `trial-expired.sh`

1. Starts 3 brokers: they store a 30-day trial in `_confluent-command` (`Trial license for Confluent Enterprise expires
   in 30 days on <date>.`).
2. Creates `filestream-sink`: the worker logs `Validating Confluent License` before starting it, and the license record
   of `_confluent-command` (key `CONFLUENT_LICENSE`, a JWT) is decoded: `"licenseType":"trial"` and its expiry.
3. Moves the clock of the `connect` container 31 days ahead with `playground debug clock --offset +31d` (after letting
   the brokers accept records from the future: `log.message.timestamp.after.max.ms`). The worker restarts and the
   connector fails its check: `❌ FAILED 0:🟢 RUNNING`, its task still runs.
4. Deletes `_confluent-command` and restarts the connector: it runs again with a **new** 30-day trial, which shows why
   deleting the topic is not a fix.
5. Puts the clock back (`--reset`).

### `connector-license-properties.sh`

1. `playground connector validate` accepts a config with `"confluent.license": ""`.
2. The same config fails when the connector starts: the worker injects its `confluent.license` / `confluent.topic*`
   properties only into connectors that set none of them.
3. Fix 1: the connector sets them all (`confluent.topic.bootstrap.servers`, plus the security on a secured cluster,
   which `playground connector create-or-update` adds for you). Fix 2, the usual one: no `confluent.*` key in the
   connector (`Injecting Confluent license properties into connector 'filestream-sink'`).

### `license-topic-unreachable.sh`

1. Creates the connector with its own `confluent.topic.bootstrap.servers`, sent as is with
   `--skip-automatic-connector-config` (otherwise the playground adds the security of the environment to
   `confluent.topic.*`): `broker:19092` on plaintext, `broker:9092` without security in a secured environment (the
   broker logs `Failed authentication … Unexpected Kafka request of type METADATA during SASL handshake.` on
   sasl-plain).
2. About 3 minutes later the connector is `FAILED`, and the `filestream-sink-license-manager` client logs
   `Node -1 disconnected` in a loop.
3. Fix: no `confluent.*` key in the connector, it gets the bootstrap servers and the security of the worker.

### `invalid-license-key.sh`

1. Starts the worker with `CONNECT_CONFLUENT_LICENSE: not-a-license`.
2. The connector fails even though `_confluent-command` holds a valid trial (or the developer license): a key that is
   set and wrong wins. The error quotes the refused value: a customer log with a real key in it holds that key.

## Reproduction model

```bash
playground repro bootstrap -f "$PWD/trial-expired.sh" -d "123456 stored license expired" --no-run
```

Then put the customer's connector config in the model (`playground connector create-or-update` adapts its bootstrap
servers and removes its `confluent.license` value: never run a repro with a customer key), and keep the step that
reproduces their case.

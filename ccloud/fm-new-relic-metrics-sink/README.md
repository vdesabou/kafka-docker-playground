# Fully Managed New Relic Metrics Sink connector

## Objective

Quickly test the [Fully Managed New Relic Metrics Sink](https://docs.confluent.io/cloud/current/connectors/cc-new-relic-metrics-sink.html) connector.

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

### New Relic setup

1. Sign up for a [New Relic account](https://newrelic.com/signup) (the free tier is enough) and note the data center region chosen at sign-up (`US` or `EU`).
2. Account ID: user menu → **Administration** → **Access management** → **Accounts** (also the `account=` number in the URL).
3. In **API keys** (`https://one.newrelic.com/api-keys`):
   - copy the key of type **Ingest - License** created at sign-up (used by the connector),
   - create a key of type **User** (`NRAK-…`, used by the script to query the metrics with NerdGraph).

| Variable | Description |
| --- | --- |
| `NEW_RELIC_LICENSE_KEY` | Ingest - License key, set as `newrelic.ingest.api.key` |
| `NEW_RELIC_USER_KEY` | User key (`NRAK-…`), to query the metrics with NRQL through NerdGraph |
| `NEW_RELIC_ACCOUNT_ID` | New Relic account ID |
| `NEW_RELIC_REGION` | `US` or `EU`, set as `newrelic.datacenter.region` (must match the account) |

Store them once with `playground secrets set <name>` (`--plain` for `NEW_RELIC_ACCOUNT_ID` and `NEW_RELIC_REGION`), or export them.

## How to run

```bash
playground run -f fully-managed-new-relic-metrics-sink.sh
```

| Script | Description |
| --- | --- |
| `fully-managed-new-relic-metrics-sink.sh` | One gauge and one count metric (schemaless JSON) sent to New Relic |

## What the script does

1. Creates topic `new-relic-metrics-topic` and the fully managed `NewRelicMetricsSink` connector (`input.data.format` `JSON`, `behavior.on.error` `fail`).
2. Produces a gauge `kdp.playground.gauge` and a count `kdp.playground.count` with the current timestamp in milliseconds and a unique `run.id` attribute.
3. Verifies the `success-<connector id>` and `error-<connector id>` topics and the connector lag.
4. Waits (up to 5 minutes) until NRQL `FROM Metric SELECT latest(kdp.playground.gauge), sum(kdp.playground.count) WHERE run.id = '<run id>'` returns both metrics.
5. Asks before deleting the connector.

## Record format

Each record is one metric:

```json
{"name": "kdp.playground.gauge", "type": "gauge", "value": 7.8, "timestamp": 1764500000000, "attributes": {"host.name": "dev.server.com", "run.id": "playground-1234"}}
{"name": "kdp.playground.count", "type": "count", "value": 3, "timestamp": 1764500000000, "interval.ms": 10000, "attributes": {"host.name": "dev.server.com", "run.id": "playground-1234"}}
```

- `name`, `value` and `timestamp` are required; `type` defaults to `gauge`; `count` and `summary` also need `interval.ms`.
- `attributes` must be a map of strings: a serialized JSON string in its place fails the conversion.
- New Relic drops data points with a timestamp older than 48 hours, so use the current time.

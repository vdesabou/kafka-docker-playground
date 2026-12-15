# How to process DLQ records with a sink connector

## Objective

A sink connector with `errors.tolerance=all` sends the records it cannot process to a dead letter queue
(DLQ). Once the cause is fixed, the records must be processed again. This example shows two ways to do it:

| Script | How the DLQ records are processed |
| --- | --- |
| `process-dlq-messages-with-sink-connector.sh` | A second sink connector reads the DLQ topic, with a [subject alias](https://docs.confluent.io/platform/current/schema-registry/fundamentals/serdes-develop/index.html#subject-aliases) `dlq-value` → `avro-topic-value` so that the Avro records of the DLQ can be deserialized. Needs no extra tool, so it also works in production. |
| `replay-dlq-messages-with-playground.sh` | `playground topic dlq replay` produces the DLQ records again to their original topic (`__connect.errors.topic` header), where the original connector processes them. No second connector, no alias. |
| `errors-retry-timeout.sh` | Before the DLQ: which Schema Registry errors `errors.retry.timeout` retries (with the default settings of CP 8.4.1: none), and which go to the DLQ at once (see [Retries before the DLQ](#retries-before-the-dlq-errorsretrytimeout)) |

Both scripts start with the same failure:

1. 10 Avro records are produced to `avro-topic`.
2. The `schema-registry` container is killed, then the `filestream-sink` connector is created with a DLQ
   (`errors.deadletterqueue.topic.name=dlq`, `errors.deadletterqueue.context.headers.enable=true`): the
   AvroConverter cannot fetch the schema, so the 10 records go to `dlq`.
3. `playground topic dlq inspect --topic dlq` shows why:

```
🔢 10 record(s) of connector filestream-sink, stage VALUE_CONVERTER (io.confluent.connect.avro.AvroConverter)
  ❌ org.apache.kafka.common.errors.NetworkException: Network connection error while deserializing data for topic avro-topic: schema-registry
  🌱 root cause: java.net.UnknownHostException: schema-registry
  📍 original records: topic avro-topic partition 0 offsets 0..9 (10)
  📬 dlq partition 0 offsets 0..9
```

4. `schema-registry` is restarted: the cause is fixed.

## How to run

```bash
playground run -f process-dlq-messages-with-sink-connector.sh
```

or

```bash
playground run -f replay-dlq-messages-with-playground.sh
```

or

```bash
playground run -f errors-retry-timeout.sh
```

## Details of what the scripts do

### With a second sink connector

The subject alias lets the AvroConverter of the second connector find the schema of the DLQ records:

```bash
playground schema set-alias --subject avro-topic-value --alias dlq-value
```

The `dlq-filestream-sink` connector reads `dlq` and writes the 10 records to `/tmp/output.json`.

### With playground topic dlq replay

```bash
playground topic dlq replay --topic dlq --dry-run
playground topic dlq replay --topic dlq
```

The records are produced to `avro-topic` byte for byte (key, value, timestamp, other headers), without the
`__connect.errors.*` headers. `filestream-sink` processes them and writes them to `/tmp/output.json`. The
script then checks that none of them went back to the DLQ.

Use `--to <topic>` to replay to another topic, and `--grep <regex>` to replay only one kind of error.

## Retries before the DLQ: errors.retry.timeout

`errors.retry.timeout` (default `0`: no retry, `-1`: forever) and `errors.retry.delay.max.ms` (default `60000`, the
maximum wait between two attempts, the first one waits 300 ms and each next one twice as long) make Connect retry a
failing converter or SMT before it gives up on the record (DLQ with `errors.tolerance=all`, task FAILED with `none`).

Connect only retries `org.apache.kafka.connect.errors.RetriableException` (`RetryWithToleranceOperator`). Any other
exception goes to the DLQ (or fails the task) at the first attempt, whatever `errors.retry.timeout` is. For the
AvroConverter of CP 8.4.1, when it needs a schema it has not cached yet:

| Schema Registry | The converter throws | Retried? |
| --- | --- | --- |
| cannot be reached: host unknown, connection refused, socket timeout, TLS error | `org.apache.kafka.common.errors.NetworkException` | ❌ a Kafka `RetriableException`, not a Connect one |
| answers `408`, `500`, `503` or `504`, **default** `value.subject.name.strategy` | `DataException`, root cause `RestClientException: Service Unavailable; error code: 50301` | ❌ |
| answers `408`, `500`, `503` or `504`, `value.subject.name.strategy=io.confluent.kafka.serializers.subject.TopicNameStrategy` | `org.apache.kafka.connect.errors.RetriableException`, cause `org.apache.kafka.common.errors.TimeoutException` | ✅ until `errors.retry.timeout` |
| answers `401` / `403` | `AuthenticationException` / `AuthorizationException` | ❌ |
| the record is not in its format (`Unknown magic byte!`), schema not found (`40403`) | `DataException` | ❌ |

Why the subject name strategy matters: since CP 8.x the default `value.subject.name.strategy` (and
`key.subject.name.strategy`) is `AssociatedNameStrategy`. Before fetching the schema, it calls
`GET /associations/resources/-/<topic>?resourceType=topic&associationType=value`, falls back to `TopicNameStrategy`
only when that answers `404`, and rethrows any other error. The converter turns it into a `DataException`, which is
not retried. With `TopicNameStrategy`, the first call is `GET /schemas/ids/<id>`, whose `503` becomes the retriable
`TimeoutException`. In short: **with the default settings of CP 8.4.1, `errors.retry.timeout` retries no Schema
Registry outage.**

`errors-retry-timeout.sh` shows the first three rows. The `httpserver` container (`playground tools http-server`)
stands for a load balancer in front of Schema Registry. Output of a run on CP 8.4.1:

1. **Schema Registry killed**, `errors.retry.timeout=120000`: not retried.

   ```text
   ⏱️ 10 records in dlq-unreachable 48 seconds after the connector was created, with errors.retry.timeout=120000
     ❌ org.apache.kafka.common.errors.NetworkException: Network connection error while deserializing data for topic avro-topic: schema-registry
     🌱 root cause: java.net.UnknownHostException: schema-registry
   ```

2. **The stand-in answers 503, default subject name strategy**, `errors.retry.timeout=120000`: not retried either.

   ```text
   #7 15:10:28 GET /associations/resources/-/avro-topic?resourceType=topic&associationType=value → 503
   ⏱️ 10 records in dlq-503-default 49 seconds after the connector was created, with errors.retry.timeout=120000
     ❌ org.apache.kafka.connect.errors.DataException: Failed to deserialize data for topic avro-topic to Avro:
     🌱 root cause: io.confluent.kafka.schemaregistry.client.rest.exceptions.RestClientException: Service Unavailable; error code: 50301
   ```

3. **The stand-in answers 503, `TopicNameStrategy`**, `errors.retry.timeout=180000`: retried. The task is RUNNING,
   writes nothing, sends nothing to the DLQ and logs nothing at INFO. The consumer lag grows. Once the stand-in answers
   with the schema, the 10 records are written and the DLQ stays empty.

   ```text
   #2 15:11:22 GET /schemas/ids/1?fetchMaxId=false&subject=avro-topic-value → 503
   🔎 30 seconds of 503: task RUNNING, 0 record(s) in dlq-503, 0 line(s) written
   DEBUG [filestream-sink-503|task-0] Sleeping for up to 2400 millis (org.apache.kafka.connect.runtime.errors.RetryWithToleranceOperator:324)
   DEBUG [filestream-sink-503|task-0] Sleeping for up to 4800 millis (org.apache.kafka.connect.runtime.errors.RetryWithToleranceOperator:324)
   ✅ the 10 records are in /tmp/output-503.json, 0 in dlq-503
   ```

4. **503 forever, `TopicNameStrategy`, `errors.tolerance=none`** (the default), `errors.retry.timeout=30000`: the
   task is FAILED once the retries are exhausted.

   ```text
   ⏱️ task FAILED 36 seconds after the connector was created, with errors.retry.timeout=30000
   org.apache.kafka.connect.errors.ConnectException: Tolerance exceeded in error handler
   Caused by: org.apache.kafka.connect.errors.RetriableException: Failed to deserialize data for topic avro-topic to Avro:
   Caused by: org.apache.kafka.common.errors.TimeoutException: Error retrieving Avro value schema for id SchemaId{schemaType='AVRO', id=1, guid='null', messageIndexes=null}
   ```

Good to know:

- The retry deadline is per operation, so per record: with `errors.tolerance=all` and a retried error that lasts,
  **each** record waits `errors.retry.timeout` before it goes to the DLQ.
- The converter caches the schemas (and the subject names) it has already fetched: a Schema Registry outage only
  hurts records with a schema id the task has not seen yet, or a task that starts during the outage.
- To see the retries, set `org.apache.kafka.connect.runtime.errors.RetryWithToleranceOperator` to DEBUG
  (`playground debug log-level set --package org.apache.kafka.connect.runtime.errors --level DEBUG`): `Sleeping for up
  to <n> millis`.


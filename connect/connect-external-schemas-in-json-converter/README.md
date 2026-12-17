# KIP-1054: Support external schemas in JSONConverter

## Objective

Quickly test [KIP-1054: Support external schemas in JSONConverter](https://cwiki.apache.org/confluence/display/KAFKA/KIP-1054%3A+Support+external+schemas+in+JSONConverter), using the FileStream Sink connector.

A `JsonConverter` with `schemas.enable=true` requires every record to carry a `{"schema": ..., "payload": ...}` envelope. Since [KAFKA-16913](https://issues.apache.org/jira/browse/KAFKA-16913) (Apache Kafka 4.2.0, CP 8.2) the Connect schema can be given once in the connector configuration, with `value.converter.schema.content`, so plain JSON records without an envelope can be sent to a sink that needs a schema, without Schema Registry.

## Prerequisites

CP 8.2 or later is required (support for the `value.converter.schema.content` configuration property). The scripts are skipped otherwise (`exit 111`).

## How to run

```bash
playground run -f filestream-sink-external-schemas-in-json-converter.sh
```

| Script | Description |
| --- | --- |
| `filestream-sink-external-schemas-in-json-converter.sh` | FileStream sink using `JsonConverter` with an external schema set in `value.converter.schema.content` |
| `filestream-sink-without-schema-content.sh` | The same sink without `schema.content`, the failure it gives, the fix, and a record that does not match the schema |

## What the script does

1. Produces one schemaless JSON record (`{"id": "emp_001", "name": "Kevin"}`) to topic `filestream` with `playground topic produce`.
2. Creates the `filestream-sink` connector with `value.converter.schemas.enable=true` and the Connect schema provided in `value.converter.schema.content`.
3. Waits for `Struct{id=emp_001,name=Kevin}` in `/tmp/output.json` in the `connect` container, and fails if it is not there within 60 seconds.

## Without schema.content: the failure, the fix, a record that does not match

`filestream-sink-without-schema-content.sh` is the support-facing version of the same example: it shows what a sink does with plain JSON records *before* the schema is given to the converter, and what happens when a record does not match it.

```bash
playground run -f filestream-sink-without-schema-content.sh
```

1. Produces the same plain JSON record, then creates the sink with `value.converter.schemas.enable=true` and **no** `schema.content`. The task fails with:

   ```
   org.apache.kafka.connect.errors.DataException: JsonConverter with schemas.enable requires "schema" and "payload" fields and may not contain additional fields. If you are trying to deserialize plain JSON data, set schemas.enable=false in your converter configuration.
   ```

   The error is checked in the digest of `playground container logs --container connect --errors`.

2. Updates the same connector with `value.converter.schema.content`. The task is restarted by the update (`playground connector restart --only-failed` covers the case where it is not), reads the record again and writes `Struct{id=emp_001,name=Kevin}`.

3. Produces `{"id": "emp_002"}`, which does not have the `name` field the schema declares as `"optional": false`. The task fails with:

   ```
   org.apache.kafka.connect.errors.DataException: Invalid null value for required STRING field
   ```

   A field of the record that the schema does not declare is ignored instead, silently.

4. Updates the connector with `"optional": true` on `name` — the schema is a configuration, so changing it means updating the connector — and checks that `Struct{id=emp_002}` is written.

Records that were not committed before a failure are read again when the task restarts, so `/tmp/output.json` can hold `Struct{id=emp_001,name=Kevin}` twice.

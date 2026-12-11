# 🍪 Deep dive: `playground topic produce`

The command that writes test data for you: give it a schema and it registers the schema and sends realistic random
records that match it. Give it an exact payload and it sends that. The same command works on every environment
(plaintext, SASL, mTLS, Kerberos, RBAC, CFK, Confluent Cloud). Takes about 15 minutes to read and run.

> [!TIP]
> In a hurry? Watch the short video session [📨 Produce realistic test data](/sessions?id=📨-produce-realistic-test-data)
> first. This page goes further: how the command works under the hood, its gotchas, a hands-on lab and recipes for
> support repros.

| You give | What is sent | Serializer | Schema registered |
| --- | --- | --- | --- |
| an **Avro** schema (`"type": "record"`) | random records, generated with `avro-tools random`, values made realistic from the field names | `kafka-avro-console-producer` | yes, `<topic>-value` |
| a **JSON Schema** (`"type": "object"`) | random records, generated with `json-schema-faker` | `kafka-json-schema-console-producer` | yes |
| a **Protobuf** schema (`proto3`) | random records, generated with `protobuf-faker` | `kafka-protobuf-console-producer` | yes |
| a **datagen** schema (Avro with `arg.properties`) | JSON strings, generated with `avro-random-generator` (same generator as the Datagen source connector) | `kafka-console-producer` | **no** |
| a **Materialize datagen** JSON (`"_meta"`) or SQL (`CREATE TABLE`) | JSON strings, faker values | `kafka-console-producer` | no |
| anything else (`'{"id": %g}'`, a text) | the payload itself (**raw**) | `kafka-console-producer` | no |

---

## 1. Mental model (the 3 things to remember)

1. **It generates a pool of distinct records, then repeats it.** `--nb-messages 1000000` doesn't mean a million
   different records. The generator runs once, in a Docker image, for at most `--max-nb-messages-to-generate`
   records, and that pool is sent again and again until `--nb-messages` is reached. The output says so:
   `10 records were generated (3 different records, repeated)`. Default pool size:

   | Format | Default pool |
   | --- | --- |
   | Avro, JSON Schema, datagen | 100000 |
   | Protobuf (the generator is slow) | 50 |
   | Materialize datagen JSON / SQL | 1000 |
   | with `--record-size` | 100 |
   | with `--nb-messages -1` | 1000 at most |

   `%g` (and the number in a raw key like `order-007`) are replaced **when the records are sent**, so they keep counting
   across the repeats: `{"id": %g}` sends `{"id": 1}` … `{"id": 1000000}` even with a pool of one record.

2. **The format decides the serializer, and the format is detected from keywords.** In this order: `proto3` →
   Protobuf, `"type": "object"` → JSON Schema, `"_meta"` → JSON, `CREATE TABLE` → SQL, `arg.properties` → datagen,
   `"type": "record"` → Avro, otherwise raw. Avro, JSON Schema and Protobuf go through the Schema Registry
   serializers (magic byte + schema id, schema auto-registered under `<topic>-value` with the default
   `TopicNameStrategy`). Everything else is sent as plain bytes by `kafka-console-producer`, **datagen included**:
   a datagen schema gives JSON records, not Avro ones. Two consequences:
   - a raw payload that happens to contain `"type": "record"` is taken for an Avro schema and fails. Use
     `--value-format raw` (or `--key-format`) to skip detection.
   - key and value must agree: a Schema Registry key needs a Schema Registry value of the **same** format.

3. **It runs next to Kafka, with the environment's credentials.** The console producer runs inside the `connect`
   container (`docker exec`), in `connect-0` with `kubectl exec` on CFK, or in a throw-away container of the connect
   image with the `.ccloud` configuration on Confluent Cloud. The bootstrap server, Schema Registry URL and security
   properties (SASL, mTLS, Kerberos `kinit`, RBAC basic auth) are added for you, which is why the same command line
   works on every environment. The topic is created if it doesn't exist. `--verbose` prints the exact
   `docker exec … kafka-*-console-producer …` command it runs.

---

## 2. What to send: schema, payload, file

```bash
# a schema on stdin: random records that match it (quoted heredoc, so that %g and $ survive the shell)
playground topic produce -t customers --nb-messages 10 << 'EOF'
{
  "type": "record", "name": "Customer", "namespace": "com.example",
  "fields": [ {"name": "id", "type": "int"}, {"name": "name", "type": "string"} ]
}
EOF

# a schema file, or a predefined one (<tab> completion lists them, from scripts/cli/predefined-schemas/)
playground topic produce -t leads --nb-messages 10 --value scripts/cli/predefined-schemas/avro/lead.avsc
playground topic produce -t leads --nb-messages 10 --value @predefined-schemas/protobuf/customer.proto

# realistic Avro values: picked from the field names, or chosen with a "faker" attribute (any faker method, with its arguments)
playground topic produce -t bookings --nb-messages 5 << 'EOF'
{
  "type": "record", "name": "Booking", "namespace": "com.example",
  "fields": [
    {"name": "booking_id", "type": {"type": "string", "logicalType": "uuid"}},
    {"name": "email", "type": "string"},
    {"name": "price", "type": "double"},
    {"name": "status", "type": "string", "faker": "helpers.arrayElement(['CONFIRMED', 'CANCELLED', 'CHECKED_IN'])"},
    {"name": "passengers", "type": "int", "faker": "number.int({ min: 1, max: 6 })"},
    {"name": "airport", "type": "string", "faker": "airline.airport"},
    {"name": "seat", "type": ["null", "string"], "default": null, "faker": "airline.seat"}
  ]
}
EOF

# an exact payload, %g being the record number
playground topic produce -t ticks --nb-messages 5 --value '{"tick": %g}'

# an exact record, serialized with a schema: --forced-value + the schema
playground topic produce -t customers --forced-value '{"id": 42, "name": "x"}' < customer.avsc

# no schema at hand: derive one from a JSON record (AVRO, JSON or PROTOBUF)
echo '{"order_id": 1, "customer": "acme", "amount": 9.99}' | playground topic produce -t orders --derive-value-schema-as AVRO
```

Gotchas:

- **`--derive-value-schema-as` keeps the shape of your record, not its values.** It derives a schema, then generates
  random records from it (`amount: 4519.23`, not `9.99`). To send the record itself, add `--forced-value` with the same
  JSON.
- **`--generate-only`** prints the records without sending anything. Use it to get the skeleton of a record for a
  complex schema, edit one, and send it with `--forced-value`.
- **Raw payloads** from stdin: one JSON per line → one record per line; one multi-line JSON document → minified into a
  single record; any other text → one record per line. A line between double quotes is only taken for an Avro
  schema when it is a primitive type (`"string"`, `"long"`…): `"John","Doe"` is a raw record.
- **Avro values are picked from the field names.** `avro-tools random` gives the structure, then each string or
  number is replaced by a faker value that matches its name: `email` → `Nia.Legros@yahoo.com`, `city`, `country`,
  `phone`, `url`, `*_id` → `12IIZNBQ7J`, a `uuid` logical type → a real UUID, `price` / `amount` / `balance` →
  `1081.32`, `age` → 18 to 90, `quantity` / `*_count` → 1 to 100, `description` → a sentence; a field with no hint gets a
  few words. A plain `id` or `count` (and any other `int` / `long` without a hint) keeps the sequence of `avro-tools`:
  `1`, `2`, `3`… Enums, booleans, bytes, decimals, dates and timestamps are kept as generated, unless the field has a
  `faker` attribute. The example above gives:

  ```json
  {"booking_id":"80f17400-0b7f-4aac-8607-dd0cb80d7402","email":"Jeanne83@hotmail.com","price":6523.09,"status":"CANCELLED","passengers":6,"airport":"Nadi International Airport","seat":{"string":"15D"}}
  ```

  To choose the generator of a field, add a `faker` attribute with any method of [faker](https://fakerjs.dev/api/),
  arguments written as in its docs (nothing is evaluated: only literal arguments). The attribute is registered with
  the schema and ignored by Avro:

  | `"faker": …` | Gives |
  | --- | --- |
  | `"internet.email"` (or `"faker.internet.email()"`) | `Lucas.Mraz62@hotmail.com` |
  | `"helpers.arrayElement(['NEW', 'SHIPPED', 'DELIVERED'])"` | one of the values: a status, a type, a country code… |
  | `"number.int({ min: 1, max: 6 })"` on an `int` / `long` | `4` |
  | `"number.float({ min: 10, max: 100, fractionDigits: 2 })"` on a `double` | `57.31` |
  | `"string.alphanumeric({ length: 8, casing: 'upper' })"` | `K3J9Q0ZD` |
  | `"date.soon({ days: 30 })"` on a `string` | `2026-12-25T00:02:47.129Z` |
  | `"date.recent({ days: 30 })"` on a `timestamp-millis` / `-micros`, `date`, `time-millis` | the date, converted to the logical type (epoch millis or micros, days since epoch…) |
  | `"number.float({ min: 1, max: 5000, fractionDigits: 2 })"` on a `decimal` (bytes or fixed) | `1352.67`, encoded with the `scale` of the schema |
  | `"airline.airport"`, `"company.name"`, `"commerce.productName"`, `"finance.iban"`, `"vehicle.vin"` | a value of the topic (an object gives its `name`) |

  Two predefined schemas are complete examples:
  - `@predefined-schemas/avro/customer.avsc`: `faker` attributes give a full street address, a `last_sale_price`
    decimal between 1 and 5000, a `last_sale_date` timestamp in the last 90 days and a `last_connection` date in the
    last 30 days; the names give `first_name` / `last_name`, `count` stays a sequence.
  - `@predefined-schemas/avro/lead.avsc` (a Salesforce Lead): `faker` attributes give its picklists (`Status`,
    `LeadSource`, `Industry`, `Rating`, `Salutation`), an 18-character `Id` and a job `Title`, the field names do the
    rest (`Email`, `Phone`, `City`, `PostalCode`, `Latitude`…).

  A wrong method stops the rewrite: `⚠️ could not make the generated avro values realistic, sending the avro-tools values: field seat: "faker": "airline.sit" is not a faker method`
  and the records are sent with the `avro-tools` values.
- **Avro unions** are shown in their JSON encoding (`{"string": "Ona"}`): that's the form `--forced-value` expects
  too.
- `--no-null` never generates `null` for optional fields (Avro and JSON Schema only, forced by `--record-size`).

---

## 3. Keys, headers, tombstones

```bash
# raw key with a number: the counter starts there and keeps the zero padding (order-007, order-008, …)
playground topic produce -t orders --nb-messages 3 --key 'order-007' --value '{"id": %g}'

# %g in the key, and headers on every record
playground topic produce -t orders --nb-messages 3 --key 'k%g' --headers 'source:web,version:2' --value '{"id": %g}'

# a key with a schema (same format as the value): random keys too, or an exact one with --forced-key
playground topic produce -t leads --nb-messages 2 --key @predefined-schemas/avro/key.avsc < scripts/cli/predefined-schemas/avro/lead.avsc

# tombstone: null value for that key
playground topic produce -t orders --tombstone --key 'order-007'
```

Gotchas:

- A raw key **without** a number is the same for every record. With a number, it's incremented per record.
- Headers apply to every record. Header keys and values can't contain `,` or `:` (the separators). Records
  themselves can contain `|` or `,`: key, value and headers are joined with an ASCII control character internally.
- `--tombstone` without `--key` sends a record with a null key **and** a null value (with a warning).
- `--headers` and `--tombstone` need CP 7.2+, `--schema-id-in-header` CP 8.1.1+: the command fails early
  otherwise.
- `--forced-key` without `--key` sends that key, as a string, on every record.
- An empty stdin (a script or CI with nothing piped) is the same as no stdin: `❌ stdin is empty you probably forgot
  to set --value !`, or, with `--forced-value`, that value is the payload.
- Two `produce` running at the same time (an infinite producer in the background and another one) don't share any file:
  each run copies its schemas to its own files in the container, removed at the end.
- The flag combinations are checked before anything is generated or created: `--validate`, the subject name
  strategies and `--schema-id-in-header` need a value with a schema (avro, json-schema, protobuf).
- A console producer that dies fails the command: a record that doesn't match the schema (`SerializationException`), a
  schema refused by the registry, a wrong `--producer-property`. The output is
  `❌ the console producer failed (exit code 1) while producing to topic orders: <first exception>`, exit 1. A record
  the producer could not send (`RecordTooLargeException`, authorization) is only logged by the console producer, which
  still exits 0: that case is caught from its output (`❌ N record(s) could not be sent to topic …`).

### Transactions: `--transactional-id`

```bash
# committed (default), aborted, or left open: an open transaction blocks read_committed consumers
playground topic produce -t payments --nb-messages 10 --value 'payment-%g' --transactional-id payments-txn --transaction open --transaction-timeout 900000
# 💱 --transactional-id is set: the records are produced to staging topic _playground-txn-payments (1 partitions), then copied to topic payments in one transaction of payments-txn (--transaction open)
# records sent in the transaction of payments-txn: 10 {0=10}
# transaction left open, the coordinator aborts it after transaction.timeout.ms (900000 ms)
```

The console producers have no transaction support, so the records are first produced as usual (keys, headers,
schemas, partitioning) to a hidden staging topic with the same number of partitions. A small transactional producer
(`scripts/cli/src/transactional-copier`, built with Maven in Docker on first use, run with the `kafka-clients` of the
broker container) then copies them byte for byte, partition by partition and in order, in one transaction, and
commits it, aborts it or leaves it open. With the default subject name strategy, the schemas are registered under
the subjects of the topic (same schema id). The staging topic and its subjects are deleted at the end, also when the
command fails. Ctrl-C during the staging write copies nothing: no transaction is committed.

- `--transaction open` stops the producer without ending the transaction: the coordinator aborts it after
  `--transaction-timeout` (default 60000 ms, at most `transaction.max.timeout.ms` of the brokers, 15 minutes). Until
  then `read_committed` consumers don't read past its first record, even records produced after it without
  transaction. See it with `playground broker transactions describe-producers --topic <t>`, end it with
  `playground broker transactions abort` (see the [brokers and transactions deep dive](/deep-dive-broker.md)).
- Not on Confluent Cloud, and not with `--nb-messages -1`. `--producer-property` applies to the staging write, not
  to the transactional producer.

---

## 4. Volume, pace and size

```bash
# a lot of records: sent in batches of 300000 (--max-nb-messages-per-batch), with linger.ms=1000 and batch.size=500000
playground topic produce -t load --nb-messages 2000000 --value '{"id": %g}'

# a steady flow until ctrl-c: 20 records/s, progress logged every 10 seconds
playground topic produce -t ticks --nb-messages -1 --throughput 20 --value '{"tick": %g}'

# 100 records/s for 10 minutes, in the background: the command returns, you inject a fault meanwhile
playground topic produce -t orders --value '{"id": %g}' --rate 100 --duration 10m --background
playground topic produce -t orders --status        # running or ended, records sent so far, log
playground topic produce -t orders --stop          # ends it (or collects the result of one that ended)

# big records: the first string field is padded to reach the size
playground topic produce -t big --nb-messages 2 --record-size 2000000 < scripts/cli/predefined-schemas/avro/lead.avsc

# partitions, compression, any producer property
playground topic produce -t orders --nb-messages 100 --nb-partitions 3 --key 'k%g' --compression-codec zstd \
  --producer-property acks=all --producer-property client.id=repro --value '{"id": %g}'
```

What happens behind the flags:

| Flag | What it does |
| --- | --- |
| `--nb-messages -1` | infinite, in batches; ctrl-c stops and prints the exact number of records sent |
| `--throughput N` (alias `--rate N`) | at most N records per second (paced on the host, before the producer) |
| `--duration 10m` | stops after that time (`s`, `m`, `h`); without `--nb-messages`, records until then. The summary says `(end of --duration 10m)` |
| `--background` | the schemas, the topic and the first checks run in the foreground (errors show at once), then the records flow in a detached process: closing the terminal doesn't stop it. Without `--nb-messages`: until `--duration` or `--stop`. Its log is `/tmp/playground-topic-produce/<topic>-<date>-<pid>.log` |
| `--status` / `--stop` (with `-t <topic>`) | the background producers of the topic: running or ended, records sent so far (updated every second) / ends them: the producer sends what it has and exits, then the exact number of records sent is printed, `(stopped with --stop)` |
| `--sleep-time-between-batch N` | pause N seconds between batches (bursty load) |
| `--record-size N` | pads the **first string field** of each record (nested fields and the `string` branch of an Avro union included, only that one); above 1 MB, also sets `max.request.size`, `buffer.memory`, `request.timeout.ms` (60 s instead of the 1.5 s of the console producer) and the topic's `max.message.bytes` for you |
| `--nb-partitions N` | creates the topic with N partitions (1 by default). If it exists with another count, `--nb-partitions 1` included: **re-created when empty, error when not** |
| `--delete-topic` | deletes the topic and its subjects first: a clean slate on re-runs |
| `--consume` | reads the topic back right after (`topic consume --min-expected-messages <sent>`) |

Gotchas:

- **Each call costs a few seconds** (generator container + producer JVM). In a loop, one call per record is slow:
  produce N records in one call instead.
- `--stop` waits 60 seconds for the producer to flush. When the brokers are unreachable (the fault you injected), it
  kills it: warning `did not stop within 60 seconds`, exit code 1, the number of records sent so far, the last ones
  may be lost. `playground stop` also ends the background producers started from the same folder.
- `--background` can't be combined with `--transactional-id`, `--consume` or `--generate-only`.
- `--record-size` with a schema that has no string field can't reach the size (warning
  `could not find string field`).
- Because of the pool, 1 million records with `--record-size` are 100 distinct big records repeated: fine for
  throughput tests, not for deduplication or compaction tests (raise `--max-nb-messages-to-generate`).
- **Slower than expected, without error?** A client quota of the brokers: the summary ends with
  `🚥 the brokers throttled the producer <client.id> N time(s): it is over a client quota (playground quota get …)`.
- When the producer itself fails (a schema refused by Schema Registry), the summary gives the root cause (the last
  `Caused by:`, not the `SerializationException: Error registering Avro schema{…}` wrapper), and for an incompatible
  schema the `schema check-compatibility` command that explains it field by field.
- When records fail, the summary gives the exception of the **first failed record**
  (`❌ 5 record(s) could not be sent to topic payments: …NotEnoughReplicasException…`), not the warnings the producer
  recovered from (a stopped broker it could not reconnect to).

---

## 5. Schema Registry knobs

| Flag | Use it to reproduce |
| --- | --- |
| `--value-subject-name-strategy TopicRecordNameStrategy` (`RecordNameStrategy`) | several event types in one topic: registers `<topic>-<record full name>` |
| `--compatibility BACKWARD\|FORWARD\|FULL\|NONE…` | sets the compatibility of the subject before producing: an incompatible schema then fails to register |
| `--schema-id-in-header` | the schema id in a record header instead of the payload prefix (`HeaderSchemaIdSerializer`, CP 8.1.1+) |
| `--validate` (+ `--validate-config enhanced.avro.schema.support=true` …) | runs one record through the Connect converter (built for the running CP version, inside the `connect` container) with these converter settings, before sending: catches schemas a sink converter will reject |

- The schema is auto-registered: the same schema on two topics gets the **same id** in two subjects.
- Avro records are produced with `avro.use.logical.type.converters=true` (dates, decimals as logical types).
- `--validate` needs a local `connect` container (not CFK, not Confluent Cloud) and builds a small jar with Maven the
  first time: slow once, then cached.

---

## 6. Hands-on lab (≈10 min)

```bash
playground start-environment --environment plaintext
```

**Step 1: the pool**

```bash
playground topic produce -t lab-pool --nb-messages 10 --max-nb-messages-to-generate 3 < scripts/cli/predefined-schemas/avro/lead.avsc
# ✨ 10 records were generated (3 different records, repeated)    <- records 1, 4, 7, 10 are the same
```

**Step 2: keys and headers**

```bash
playground topic produce -t lab-keys --nb-messages 3 --key 'order-007' --headers 'source:web,version:2' --value '{"id": %g}'
playground topic consume -t lab-keys --min-expected-messages 3 --timeout 30
# Headers:source:web,version:2|Key:order-007|Value:{"id": 1}
# Headers:source:web,version:2|Key:order-008|Value:{"id": 2}
# Headers:source:web,version:2|Key:order-009|Value:{"id": 3}
```

**Step 3: datagen is JSON, not Avro**

```bash
playground topic produce -t lab-trades --nb-messages 2 < scripts/cli/predefined-schemas/datagen/stock_trades_schema.avro
# {"side":"BUY","quantity":3085,"symbol":"ZVV","price":982,"account":"ABC123","userid":"User_6"}
playground schema get --subject lab-trades-value
# ❌ No schema found !                                          <- plain JSON strings
```

**Step 4: derived schema, random values vs your values**

```bash
echo '{"order_id": 1, "customer": "acme", "amount": 9.99}' | playground topic produce -t lab-derived --nb-messages 2 --derive-value-schema-as AVRO
# {"amount":0.45091880238825,"customer":"Furman","order_id":1}  <- the shape, not the values
echo '{"order_id": 1, "customer": "acme", "amount": 9.99}' | playground topic produce -t lab-exact --derive-value-schema-as AVRO \
  --forced-value '{"order_id": 1, "customer": "acme", "amount": 9.99}' --consume
# Value:{"amount":9.99,"customer":"acme","order_id":1}|ValueSchemaId:2
```

**Step 5: detection trap, then `--value-format`**

```bash
playground topic produce -t lab-raw --value '{"type": "record", "note": "not a schema"}'
# 🔮 value schema was identified as avro
# org.apache.avro.SchemaParseException: No name in schema
playground topic produce -t lab-raw --value '{"type": "record", "note": "not a schema"}' --value-format raw
```

**Step 6: tombstone, then the partition guard**

```bash
playground topic produce -t lab-keys --tombstone --key 'order-007'
# order-007|NULL   🧟 Sending tombstone(s)
playground topic produce -t lab-keys --nb-partitions 3 --value x
# --nb-partitions is set, but topic is not empty, delete it first and retry
```

**Step 7: a steady flow**

```bash
playground topic produce -t lab-ticks --nb-messages -1 --throughput 5 --value '{"tick": %g}'
# 🐢 --throughput is set, sending at most 5 records per second
# 💯 51 records sent so far...                                   <- every 10 s; ctrl-c to stop
playground topic get-number-records --topic lab-ticks
```

**Step 7b: steady traffic in the background, while something else happens**

```bash
playground topic produce -t lab-steady --value '{"id": %g}' --rate 20 --duration 10m --background
# 🌙 producing in the background to topic lab-steady (pid 51746, id lab-steady-20261120-121235-51091)
#    📄 log:     tail -f /tmp/playground-topic-produce/lab-steady-20261120-121235-51091.log
playground topic produce -t lab-steady --status
# 🌙 lab-steady-20261120-121235-51091: 🟢 running, 205 records sent, rate 20/s, since 2026-11-20 12:12:35, for 10m
# … inject a fault here: playground broker rolling-restart, playground debug block-traffic …
playground topic produce -t lab-steady --stop
# ✅ lab-steady-20261120-121235-51091: 📤 produced 308 records to topic lab-steady (stopped with --stop), took: 0min 17sec
playground topic get-number-records --topic lab-steady     # 308: nothing lost
```

**Step 8: transactions, aborted then committed**

```bash
playground topic produce -t lab-txn --nb-messages 3 --value 'paid-%g' --transactional-id lab-txn-id --transaction abort
# records sent in the transaction of lab-txn-id: 3 {0=3}
# transaction aborted
playground topic consume --topic lab-txn --isolation-level read_committed --count     # 0
playground topic produce -t lab-txn --nb-messages 3 --value 'paid-%g' --transactional-id lab-txn-id
# transaction committed
playground topic consume --topic lab-txn --isolation-level read_committed --count     # 3: the aborted ones are skipped
playground topic consume --topic lab-txn --count                                       # 6: read_uncommitted reads them all
```

```bash
playground stop
```

---

## 7. Recipes for support repros

| Customer symptom | Command |
| --- | --- |
| "sink fails with `Unknown magic byte!`" | send raw JSON to a topic the sink reads with `AvroConverter`: `--value '{"id": %g}'` (no schema, no magic byte) |
| "this one record breaks the connector" | `--generate-only` with the customer's schema for the skeleton, edit, then `--forced-value '<record>'` + the schema |
| "the bug depends on the values (a status, a range, a format)" | the customer's schema with a `faker` attribute on the fields that matter: `"faker": "helpers.arrayElement(['NEW', 'CANCELLED'])"`, `"faker": "number.int({ min: 1, max: 5 })"` |
| "the customer only gave a sample JSON" | `--derive-value-schema-as AVRO --forced-value '<sample>'` (the schema of the sample, the sample itself) |
| "deletes are not applied / tombstones crash the sink" | `--tombstone --key '<id>'` after a few records with the same key |
| "several event types in one topic" | one call per schema with `--value-subject-name-strategy TopicRecordNameStrategy` |
| "the sink converter rejects the schema" | `--validate --validate-config <converter setting>` with the customer's schema |
| "`RecordTooLargeException` / big documents" | `--record-size 2000000` (producer and topic limits are raised for you, the consumer or sink limits are not) |
| "SMT / routing based on headers" | `--headers 'type:invoice,region:eu'` |
| "ordering per key, several partitions" | `--nb-partitions 3 --key 'k%g'` (or a fixed key to pin one partition) |
| "lag, rebalances under steady load" | `--rate 50 --background`, then `playground connector show-lag` |
| "records lost / duplicated during a rolling restart, an outage, a DNS or clock change" | `--rate 100 --duration 5m --background`, inject the fault (`broker rolling-restart`, `debug block-traffic`, `debug dns`, `debug clock`), `--stop`: compare the records sent with the topic (`topic get-number-records`) or the target (`connector reconcile`) |
| "schema id in headers (new serializers)" | `--schema-id-in-header` (CP 8.1.1+) |
| "`read_committed` consumer / exactly-once pipeline: committed, aborted or never ending transactions" | `--transactional-id <id> --transaction commit\|abort\|open` (`--transaction-timeout 900000` keeps an open one 15 minutes), then `topic consume --isolation-level read_committed --count` and `broker transactions describe-producers --topic <t>` |

In a repro model, produce **before** creating a sink when the bug is on existing data, and use a quoted heredoc for the
schema:

```bash
playground topic produce -t orders --nb-messages 10 --key 'order-%g' << 'EOF'
{ "type": "record", "name": "Order", "fields": [ {"name": "id", "type": "int"}, {"name": "amount", "type": "double"} ] }
EOF
playground connector create-or-update --connector jdbc-sink << EOF
{ … }
EOF
```

---

## 8. Cheat sheet

```bash
playground topic produce -t <topic> [--nb-messages N|-1] \
  [< schema | --value '<payload>'|<file>|@predefined-schemas/<fmt>/<file>] [--forced-value '<record>'] \
  [--key '<key>'|<schema> [--forced-key '<key>']] [--headers 'k1:v1,k2:v2'] [--tombstone] \
  [--value-format raw|avro|…] [--derive-value-schema-as AVRO|JSON|PROTOBUF] [--generate-only] \
  [--throughput|--rate N] [--duration 10m] [--background] [--record-size BYTES] [--nb-partitions N] [--compression-codec zstd] \
  [--producer-property k=v] [--value-subject-name-strategy …] [--compatibility …] [--validate] \
  [--transactional-id <id> [--transaction commit|abort|open] [--transaction-timeout <ms>]] \
  [--delete-topic] [--consume] [--verbose]
playground topic produce -t <topic> --status | --stop
```

- A pool of distinct records is generated, then repeated. `%g` keeps counting.
- Avro / JSON Schema / Protobuf → Schema Registry serializer. Datagen, JSON, SQL, raw → plain bytes.
- Detection is by keywords: `--value-format raw` when a payload looks like a schema.
- `--derive-value-schema-as` = the shape. Add `--forced-value` for the values.
- Runs in the connect container with the environment's credentials: same command everywhere.
- Source: [`topic/produce.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/cli/src/commands/topic/produce.sh),
  predefined schemas in [`scripts/cli/predefined-schemas/`](https://github.com/vdesabou/kafka-docker-playground/tree/master/scripts/cli/predefined-schemas).

---

**Links**

- 🎬 Video session: [📨 Produce realistic test data](/sessions?id=📨-produce-realistic-test-data)
- 🍪 Deep dive: [`topic consume`](/deep-dive-topic-consume.md), to read back and assert what you produced
- 📖 [Producing data](/toolkit-data?id=👉-producing-data) in the Reproduction toolkit
- 🧠 CLI reference: [playground topic produce](/playground%20topic%20produce) (an example for each flag),
  [playground topic consume](/playground%20topic%20consume), [playground schema](/playground%20schema)

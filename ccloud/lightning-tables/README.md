# Lightning Tables on Confluent Cloud

## Objective

Quickly test [Lightning Tables](https://docs.confluent.io/cloud/current/lightning-tables/overview.html): a Kafka topic
materialized as a table for low-latency SQL queries. Confluent Cloud updates the table within 100 ms of new data
arriving in the topic, and the table persists independently of the topic retention.

Two scripts, one per ingestion mode (selected from the `cleanup.policy` of the topic, see
[Upsert mode](https://docs.confluent.io/cloud/current/lightning-tables/limitations.html)):

| Script | Topic | Mode | Shows |
| --- | --- | --- | --- |
| `lightning-tables.sh` | `lt_orders`, `cleanup.policy=delete` | append: every record is a row | point lookup, range scan, a record sent again is a new row, the HTTP query API |
| `lightning-tables-upsert.sh` | `lt_orders_upsert`, `cleanup.policy=compact` | upsert: the record key is the primary key | last write wins for a key, a tombstone deletes the row |
| `lightning-tables-jdbc.sh` | `lt_orders_jdbc`, `cleanup.policy=delete` | append | the Confluent JDBC driver with sqlline: `!tables`, point lookup, range scan |

For the MCP interface of the same tables (AI agents), see [ccloud/rtce](../rtce/README.md).

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

- a Basic, Standard, Enterprise or Dedicated cluster on AWS, in a region where Lightning Tables are available
  (`confluent rtce region list --cloud aws`). Otherwise the scripts exit with code 111 (skipped)
- when the script creates the cluster (`CLUSTER_NAME` not set), it's a Standard cluster, even with
  `--cluster-type basic` (`playground run` sets `CLUSTER_TYPE=basic` by default, so the script can't tell them apart).
  `--cluster-type dedicated` is kept. An existing cluster is used as is
- Confluent CLI 4.82.0 or later, logged in with a user account: `confluent lightning query` doesn't accept an API key
- the user needs `CloudClusterAdmin` (or `ResourceOwner` on the topic) to enable a Lightning Table, and `DeveloperRead`
  on the topic and the Schema Registry cluster to query it, see
  [Manage Access](https://docs.confluent.io/cloud/current/lightning-tables/access-control.html).
  `lightning-tables.sh` and `lightning-tables-jdbc.sh` also create a Global API key
- the Global API key is created with an expiration the next day (UTC) when the Confluent CLI supports
  `confluent api-key create --expiration` and API key expiration is enabled for the organization (Early Access).
  Otherwise it doesn't expire, and the cleanup deletes it when the script exits
- `lightning-tables-jdbc.sh` runs sqlline in an `eclipse-temurin:17-jre` container (the driver needs Java 17 or later),
  and downloads the driver and sqlline jars to `jdbc-jars/` the first time

Lightning Tables are billed on storage and compute (at least 1 CCU per topic once data flows): the scripts disable the
Lightning Table and delete the topic and the API key when they exit. Set `LIGHTNING_KEEP_RESOURCES=1` to keep them (see below).

## How to run

```bash
playground run -f lightning-tables<tab>
playground run -f lightning-tables-upsert<tab>
playground run -f lightning-tables-jdbc<tab>
```

| Environment variable | Description |
| --- | --- |
| `CONFLUENT_JDBC_VERSION` | version of the Confluent JDBC driver used by `lightning-tables-jdbc.sh`. Default: `1.0.0` |
| `SQLLINE_VERSION` | version of sqlline used by `lightning-tables-jdbc.sh`. Default: `1.12.0` |
| `LIGHTNING_KEEP_RESOURCES` | set to `1` to keep the Lightning Table, the topic and the Global API key (and for `lightning-tables-jdbc.sh` the JDBC properties file) for manual inspection and queries, instead of deleting them when the script exits. The script prints how to query and delete them, and writes the key, secret and Basic token to `$TMPDIR/kdp-<script>-<key>.env` (mode 600). They are billed until you delete them. Default: not set, everything is deleted |

## What the scripts do

`lightning-tables.sh`:

1. `bootstrap_ccloud_environment`: environment and cluster (an existing one, or a new one).
2. Creates topic `lt_orders` and sends 10 orders with an Avro value (`ORDER_ID`, `PRODUCT`, `QUANTITY`, `STATUS`).
   A Lightning Table needs a schema: Avro, Protobuf or JSON Schema. Upper-case field names avoid quoting the columns.
   The schemas use `arg.properties` (datagen) to control the values, so the scripts pass `--derive-value-schema-as AVRO`
   (and `--derive-key-schema-as AVRO`): the records follow the datagen spec and are sent with a registered Avro schema.
   Without it, `playground topic produce` sends a datagen schema as schemaless JSON, and with `--value-format avro` it
   ignores `arg.properties`.
3. Enables the Lightning Table, and waits until it's ready:

   ```bash
   confluent rtce rtce-topic create --cloud aws --region <region> --topic-name lt_orders --description "..." --wait
   ```

   then waits for phase `ACTIVE` in `confluent lightning query --sql "SHOW TABLES"`: a table can be queried only then.
4. `DESCRIBE lt_orders`, then waits for the 10 rows, a point lookup (`WHERE ORDER_ID = 3`, 1 row) and a range scan
   (`ORDER_ID` between 4 and 8, 5 rows) with `confluent lightning query -o json`.
5. Sends `ORDER_ID` 1 to 5 again: the table has 15 rows and `ORDER_ID = 3` returns 2 rows (append mode).
6. Creates a Global API key and runs a point lookup with the
   [HTTP query API](https://docs.confluent.io/cloud/current/lightning-tables/query/api.html):

   ```bash
   curl -X POST https://sql.<region>.aws.confluent.cloud/query/v1 \
     -H "Authorization: Basic $(printf '%s:%s' <key> <secret> | base64)" -H "Content-Type: application/json" \
     -d '{"catalog_name": "<env id>", "database_name": "<lkc id>", "query": "SELECT ... WHERE ORDER_ID = 7"}'
   ```

   A 200 response has the rows in `.result.data`. A large or slow query returns 202 and a statement ID instead.
7. When it exits (success or failure): disables the Lightning Table, deletes the Global API key and the topic.

`lightning-tables-upsert.sh`:

1. Creates topic `lt_orders_upsert` with `cleanup.policy=compact`, and sends 10 orders with an Avro key (`ORDER_KEY`
   1 to 10) and an Avro value.
2. Enables the Lightning Table, waits for `ACTIVE` and the 10 rows.
3. Sends an update of `ORDER_KEY` 2 (`QUANTITY` 99, `STATUS` delivered) and a tombstone for `ORDER_KEY` 5.
4. Checks that the table has 9 rows, `ORDER_ID = 5` returns no row, and `ORDER_ID = 2` is one row with the updated
   values.
5. When it exits: disables the Lightning Table and deletes the topic.

`lightning-tables-jdbc.sh`:

1. Creates topic `lt_orders_jdbc`, sends 10 orders, enables the Lightning Table and waits for the 10 rows (with
   `confluent lightning query`).
2. Creates a Global API key and downloads the
   [Confluent JDBC driver](https://docs.confluent.io/cloud/current/lightning-tables/query/jdbc.html)
   (`io.confluent.jdbc:confluent-jdbc`, from `https://packages.confluent.io/maven/`) and
   `sqlline-<version>-jar-with-dependencies.jar` from Maven Central.
3. Writes a `lightning-jdbc.properties` file (mode 600, in a temporary folder outside the repository):

   ```properties
   client.lightning-endpoint=sql.<region>.aws.confluent.cloud
   client.environment-id=<env id>
   client.lkc-id=<lkc id>
   client.global-api-key=<global api key>
   client.global-api-secret=<global api secret>
   ```

4. Runs sqlline with the driver class `io.confluent.jdbc.avatica.ConfluentJdbcDriver` and the URL
   `jdbc:confluent:lightning://?propertiesFile=/work/lightning-jdbc.properties`. The `lightning` segment selects
   Lightning Tables instead of Flink. Empty `-n ""` and `-p ""` stop sqlline from prompting, so the driver reads the key
   and secret from the file. It checks that `!tables` lists `lt_orders_jdbc`, that a point lookup returns 1 row and a
   range scan 5 rows.
5. When it exits: disables the Lightning Table, deletes the Global API key, the topic and the properties file.

In a JDBC client such as DBeaver or DataGrip, the catalog is the environment ID, the schema the cluster ID, and each
Lightning Table a table. Use the properties file rather than credentials in the URL: clients often log connection URLs.

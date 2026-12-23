# Tableflow on Confluent Cloud

## Objective

Quickly test [Tableflow](https://docs.confluent.io/cloud/current/topics/tableflow/overview.html): a Kafka topic
materialized as an Apache Iceberg table in Confluent Managed Storage, read through the built-in Iceberg REST Catalog
and with a Flink [snapshot query](https://docs.confluent.io/cloud/current/topics/tableflow/how-to-guides/query-engines/query-with-flink.html).

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

- a cluster on AWS or Google Cloud (the Iceberg REST Catalog endpoint used by the script), with public networking
  ("Privately networked clusters do not support Tableflow-enabled topics using Confluent-managed storage"), in a
  [region where Tableflow is available](https://docs.confluent.io/cloud/current/get-started/regions.html)
- the user logged in to the `confluent` CLI needs the
  [Tableflow prerequisites](https://docs.confluent.io/cloud/current/topics/tableflow/operate/tableflow-rbac.html)
  (`CloudClusterAdmin` on the cluster, `DeveloperRead` on the schema subjects), and must be allowed to create a
  Tableflow API key and a Flink compute pool (or set `FLINK_COMPUTE_POOL`)

Tableflow is billed (per Tableflow topic hour, data processed and managed storage): the script disables Tableflow when
it exits, and the table is then deleted asynchronously.

## How to run

```bash
playground run -f tableflow<tab>
```

| Environment variable | Description |
| --- | --- |
| `FLINK_COMPUTE_POOL` | compute pool for the snapshot query (`lfcp-xxx`). Default: an existing pool of the environment in the region of the cluster, else a new one `kdp-flink-<cloud>-<region>` |
| `FLINK_API_KEY` / `FLINK_API_SECRET` | Flink API key of the region. Default: a key created by `playground flink sql` (replaced a few days before it expires) and kept in the playground secrets store; on CI, a key per call, deleted when the call ends |

## What the script does

1. `bootstrap_ccloud_environment`: environment and cluster (an existing one, or a new one).
2. Creates topic `tableflow_orders` and sends 10 orders with an Avro key and an Avro value ("Tableflow does not support
   schemaless topics. Both the key and the value must have a schema").
3. Enables Tableflow on the topic, Iceberg format, Confluent Managed Storage, snapshots kept one day:

   ```bash
   confluent tableflow topic enable tableflow_orders --cluster <lkc> --storage-type MANAGED --table-formats ICEBERG --retention-ms 86400000
   ```

   and waits for `phase` `RUNNING` in `confluent tableflow topic describe`.
4. Creates a Tableflow API key (`confluent api-key create --resource tableflow`, deleted when the script exits and,
   with Confluent CLI 4.85.0 or later, expiring the next day in case that does not run) and reads the table through the
   Iceberg REST Catalog, like Spark, Trino or DuckDB would:
   - endpoint `https://tableflow.<region>.<aws|gcp>.confluent.cloud/iceberg/catalog/organizations/<org id>/environments/<env id>`
   - OAuth 2.0 token from `<endpoint>/v1/oauth/tokens` (client credentials = the key and secret)
   - table `<cluster id>.tableflow_orders` (namespace = cluster id, table = topic name)

   and waits until its current snapshot has `total-records` 10. "It can take around 10 minutes to materialize a newly
   created topic as an Iceberg table": on a low-throughput topic, Tableflow publishes about every 5 minutes, best-effort.
5. Runs a Flink snapshot query (`SET 'sql.snapshot.mode' = 'now'; SELECT COUNT(*) ...`) with `playground flink sql`,
   and checks that it counts 10 orders. A snapshot query reads what Tableflow materialized, unioned with the newer
   records of the topic.
6. When it exits (success or failure): disables Tableflow on the topic, deletes the Tableflow API key, the Flink
   statements and the topic.

Read the table with your own engine (Spark, Trino, DuckDB…): the endpoint and a Tableflow API key are all it needs,
see [Query engines](https://docs.confluent.io/cloud/current/topics/tableflow/how-to-guides/query-engines/overview.html).

# Real-Time Context Engine on Confluent Cloud

## Objective

Quickly test the [Real-Time Context Engine](https://docs.confluent.io/cloud/current/ai/real-time-context-engine/overview.html)
(RTCE): the Model Context Protocol (MCP) interface to [Lightning Tables](../lightning-tables/README.md). An AI agent
connects to the MCP endpoint of a cluster and queries the Lightning Tables through three tools:

| Tool | Arguments | Returns |
| --- | --- | --- |
| `listTopics` | none | the topics with a Lightning Table that the principal can read, with their description |
| `getMetadata` | `topic_name` | column names, types and primary key |
| `queryData` | `topic_name`, `query` (read-only SQL), `max_result_rows` (200 at most) | the rows |

The script does what an MCP client does, with `curl`, so that each step and its response are visible. See
[Query a Lightning Table with MCP](https://docs.confluent.io/cloud/current/lightning-tables/query/mcp.html).

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

- a Basic, Standard, Enterprise or Dedicated cluster on AWS, in a region where Lightning Tables are available
  (`confluent rtce region list --cloud aws`). Otherwise the script exits with code 111 (skipped)
- when the script creates the cluster (`CLUSTER_NAME` not set), it's a Standard cluster, even with
  `--cluster-type basic` (`playground run` sets `CLUSTER_TYPE=basic` by default, so the script can't tell them apart).
  `--cluster-type dedicated` is kept. An existing cluster is used as is
- the Global API key is created with an expiration the next day (UTC) when the Confluent CLI supports
  `confluent api-key create --expiration` and API key expiration is enabled for the organization (Early Access).
  Otherwise it doesn't expire, and the cleanup deletes it when the script exits
- Confluent CLI 4.82.0 or later
- the user needs `CloudClusterAdmin` (or `ResourceOwner` on the topic) to enable a Lightning Table, and must be allowed
  to create a Global API key. The key has the permissions of the user: `DeveloperRead` on the topic and the Schema
  Registry cluster at least, see [Manage Access](https://docs.confluent.io/cloud/current/lightning-tables/access-control.html)

The Real-Time Context Engine is billed on storage and compute (at least 1 CCU per topic once data flows): the script
disables the Lightning Table and deletes the topic and the API key when it exits. Set `LIGHTNING_KEEP_RESOURCES=1` to keep them.

## How to run

```bash
playground run -f rtce-mcp<tab>
```

| Environment variable | Description |
| --- | --- |
| `LIGHTNING_KEEP_RESOURCES` | set to `1` to keep the Lightning Table, the topic and the Global API key for manual inspection and queries, instead of deleting them when the script exits. The script prints how to query and delete them, and writes the key, secret and Basic token to `$TMPDIR/kdp-<script>-<key>.env` (mode 600). They are billed until you delete them. Default: not set, everything is deleted |

For example, to keep the endpoint and query it from Claude Code after the run:

```bash
LIGHTNING_KEEP_RESOURCES=1 playground run -f rtce-mcp<tab>
```

## What the script does

1. `bootstrap_ccloud_environment`: environment and cluster (an existing one, or a new one).
2. Creates topic `rtce_orders` and sends 10 orders with an Avro value (`ORDER_ID`, `PRODUCT`, `QUANTITY`, `STATUS`).
3. Enables the Lightning Table with a description, which is what an agent reads in `listTopics` to pick a topic:

   ```bash
   confluent rtce rtce-topic create --cloud aws --region <region> --topic-name rtce_orders --description "..." --wait
   ```

4. Creates a Global API key. The MCP endpoint uses HTTP Basic authentication with it:

   ```text
   https://mcp.<region>.aws.confluent.cloud/mcp/v1/context-engine/organizations/<org id>/environments/<env id>/kafka-clusters/<lkc id>
   Authorization: Basic base64(<key>:<secret>)
   ```

5. MCP over streamable HTTP, JSON-RPC 2.0: `initialize` (keeps the `Mcp-Session-Id` response header when there is
   one), `notifications/initialized`, `tools/list` (checks the three tools), then `tools/call`:
   - `listTopics`: waits until `rtce_orders` is listed
   - `getMetadata` with `{"topic_name": "rtce_orders"}`: checks the 4 columns
   - `queryData` with `{"topic_name": "rtce_orders", "query": "SELECT ... ORDER BY ORDER_ID LIMIT 200", "max_result_rows": 200}`:
     waits for the 10 rows, then a point lookup on `ORDER_ID = 3`
6. Prints the `claude mcp add` command to connect Claude Code to the same endpoint.
7. When it exits (success or failure): disables the Lightning Table, deletes the Global API key and the topic.

## Connect an agent

To ask questions in natural language ("which orders are still pending?"), add the endpoint to Claude Code with your own
Global API key:

```bash
claude mcp add --transport http confluent-rtce \
  "https://mcp.<region>.aws.confluent.cloud/mcp/v1/context-engine/organizations/<org id>/environments/<env id>/kafka-clusters/<lkc id>" \
  --header "Authorization: Basic $(printf '%s:%s' <global api key> <global api secret> | base64)"
```

Any MCP client with the streamable HTTP transport works the same way. The endpoint also accepts a Confluent Cloud user
sign-in and OAuth instead of an API key.

## Troubleshooting

- `listTopics` returns an empty list, or `getMetadata` / `queryData` return `FE_AUTHORIZATION_FAILED`: the principal
  of the API key can't read the topic or its schema (`DeveloperRead` on the topic and the Schema Registry cluster)
- `FE_TABLE_NOT_AVAILABLE`: the Lightning Table of the topic is disabled, or not `ACTIVE` yet
  (`confluent lightning query --sql "SHOW TABLES"`)
- the audit log records each call as `mcp.tools/call.listTopics`, `mcp.tools/call.getMetadata` and
  `mcp.tools/call.getData`, see
  [Auditable Event Methods](https://docs.confluent.io/cloud/current/monitoring/audit-logging/event-methods/real-time-context-engine.html)

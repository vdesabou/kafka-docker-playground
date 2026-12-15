# WarpStream

## Objective

Quickly test Kafka clients, Schema Registry and Kafka Connect against [WarpStream](https://docs.warpstream.com/warpstream/), the Kafka compatible streaming platform that stores its data directly in object storage, with stateless agents.

The agent runs in [local mode](https://docs.warpstream.com/warpstream/reference/cli-reference/warpstream-local) (`warpstream local`): a self-contained WarpStream cluster (Kafka, Schema Registry and Tableflow) with its metadata in memory, no WarpStream account, no connection to the WarpStream control plane. So it runs in CI. The data goes to a [MinIO](https://min.io/) bucket, an S3 compatible object store running in a container.

## How to run

```bash
playground run -f warpstream-local<tab>
```

The agent image tag defaults to `latest`. To pin it: `export WARPSTREAM_AGENT_TAG=<tag>` before the run.

## How it works

`docker-compose.plaintext.yml`:

* adds MinIO and creates the bucket `warpstream` (`mc mb`)
* copies the agent binary (`/warpstream` of `public.ecr.aws/warpstream-labs/warpstream_agent`) into a volume (service `warpstream-binary`)
* **replaces the process of the `broker` container by the WarpStream agent**. The image stays `cp-server`, so that the `kafka-*` tools that the `playground` CLI runs in the `broker` container are there: `playground topic`, `playground consumer-group`… work as usual, against WarpStream. The agent is started with:

  ```bash
  AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI7K7MDENG8bPxRfiCYEXAMPLEKEY \
  /ws/warpstream local \
    -bucketURL 's3://warpstream?region=us-east-1&s3ForcePathStyle=true&endpoint=http://minio:9000' \
    -advertiseHostnameStrategy custom -advertiseHostnameCustom broker
  ```

  `-advertiseHostnameCustom broker`: the agent advertises `localhost` by default, which only works for clients in the same container.

* leaves Schema Registry and Connect unchanged: their bootstrap server is `broker:9092`, so their internal topics (`_schemas`, `connect-configs`, `connect-offsets`, `connect-status`) are in WarpStream.

Ports of the agent, in the `broker` container:

| Port | Use |
| --- | --- |
| 9092 | Kafka protocol |
| 9094 | WarpStream Schema Registry (not used by the example, which uses the Confluent Schema Registry on `schema-registry:8081`) |
| 8080 | internal HTTP server of the Kafka agent |

## What the script does

1. produces 100 Avro records to topic `customers` with `playground topic produce` (subject `customers-value` registered in the Confluent Schema Registry, whose `_schemas` topic is in WarpStream), consumes them, and shows the schema
2. creates a Datagen source connector `datagen-orders` (Avro, 1000 records), waits until it has produced them, and consumes them
3. lists the topics of the WarpStream cluster, internal topics of Connect and Schema Registry included
4. waits for the files written by the agent in the bucket: `playground storage wait-for-objects --url s3://warpstream/warpstream --endpoint http://minio:9000`, then lists them with `playground storage ls`

## Use it in a repro

```bash
# agent logs
playground container logs -c broker --errors

# files of the agent in the bucket
playground storage ls --url s3://warpstream/warpstream --endpoint http://minio:9000
```

Note: `playground storage` needs the MinIO credentials in `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` (`AKIAIOSFODNN7EXAMPLE` / `wJalrXUtnFEMI7K7MDENG8bPxRfiCYEXAMPLEKEY`): the script exports them.

`playground get-topic-list` (used by `playground topic produce|consume|list` to check that a topic exists) lists the partition folders of `/var/lib/kafka/data` in the broker containers: the agent keeps nothing there, so it falls back to `kafka-topics --list` when it finds no partition folder.

Commands that read Confluent Server internals (`playground broker health`, `playground get-jmx-metrics -c broker`, `playground debug thread-dump -c broker`) don't apply: the broker container runs the WarpStream agent (Go), not a JVM.

Local mode keeps the metadata in memory: restarting the `broker` container starts an empty cluster, whatever the bucket contains. For a real agent (BYOC), registered to a virtual cluster of a WarpStream account, see [Deploy the Agents](https://docs.warpstream.com/warpstream/agent-setup/deploy).

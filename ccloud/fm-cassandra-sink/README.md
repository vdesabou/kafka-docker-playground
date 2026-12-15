# Fully Managed Cassandra Sink connector

## Objective

Quickly test the [Fully Managed Cassandra Sink](https://docs.confluent.io/cloud/current/connectors/cc-cassandra-sink.html) connector (`connector.class` `CassandraSink`) with a self-hosted Apache Cassandra running in Docker, using its automatic table management: `mappingMode` `IMPLICIT`, `createKeyspace`, `createTable` and `evolveTable`.

For the same connector configuration in `EXPLICIT` mode (`mapping.map`, keyspace and table created beforehand), see the [DataStax Sink](../fm-datastax-sink/) example.

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

| Variable | Description |
| --- | --- |
| `NGROK_AUTH_TOKEN` | Required. [Ngrok](https://ngrok.com) auth token, used to expose Cassandra port 9042 to the internet so that the fully managed connector can reach it ([sign up](https://dashboard.ngrok.com/signup), [get your token](https://dashboard.ngrok.com/get-started/your-authtoken)). It can also be passed as first argument |

**🚨WARNING🚨** It is considered a security risk to run this example on your personal machine since you'll be exposing a TCP port over internet using [Ngrok](https://ngrok.com). It is strongly encouraged to run it on an AWS EC2 instance where you'll use [Confluent Static Egress IP Addresses](https://docs.confluent.io/cloud/current/networking/static-egress-ip-addresses.html#use-static-egress-ip-addresses-with-ccloud) (only available for public endpoints on AWS) to allow traffic from your Confluent Cloud cluster to your EC2 instance using an EC2 Security Group.

The Ngrok web interface is available at http://localhost:4040.

## How to run

```bash
export NGROK_AUTH_TOKEN=<your ngrok auth token>
playground run -f fully-managed-cassandra-sink.sh
```

## What the script does

1. Starts an Apache Cassandra 4.1 container with username/password authentication (`cassandra`/`cassandra`) and ngrok locally, and gets the local datacenter name.
2. Produces 10 Avro records to topic `orders`, with an Avro key `{id}` (auto create table needs a schema-based key and value).
3. Creates the fully managed `CassandraSink` connector with `mappingMode` `IMPLICIT`, `keyspace` `ks`, `createKeyspace`, `createTable` and `evolveTable` set to `true`: the connector creates keyspace `ks` (SimpleStrategy, replication factor 3, writes at the default `LOCAL_ONE` still work on a single node) and table `ks.orders` with `PRIMARY KEY (id)`.
4. Waits for 10 rows in `ks.orders` and checks the primary key with `DESCRIBE TABLE`.
5. Produces 1 record with a new field `customer` (with a default, so the schema stays backward compatible): the connector adds column `customer` to the table.
6. Waits for 11 rows and checks that the new record (`alice`) is there.
7. Asks before deleting the connector.

## Using DataStax Astra

To use DataStax Astra instead, set `deployment.type` to `DataStax Astra`, `cloud.secureConnectBundle` to the base64-encoded secure connect bundle (prefixed with `data:application/octet-stream;base64,`), `auth.username` to `token` and `auth.password` to your Astra application token, and remove `contactPoints`, `port` and `loadBalancing.localDc`.

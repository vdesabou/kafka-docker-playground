# Client switchover to Confluent Cloud with Confluent Cloud Gateway

## Objective

Quickly test the [client switchover](https://docs.confluent.io/cloud/current/cp-component/gateway/gateway-migrate.html) of [Confluent Cloud Gateway](https://docs.confluent.io/cloud/current/cp-component/gateway/overview.html): "The client switchover feature of Confluent Cloud Gateway (Confluent Gateway) enables migrations from a source Kafka cluster to a destination Kafka cluster without requiring client-side changes."

A client produces and consumes through a gateway route. The route first points to a local self-managed cluster, then to the Confluent Cloud cluster of the playground. The client keeps its bootstrap server (`gateway:19092`) and its credentials: it authenticates to the gateway with SASL/PLAIN (`alice`), and the gateway swaps them for the API key of the Confluent Cloud cluster ([authentication swapping](https://docs.confluent.io/cloud/current/cp-component/gateway/gateway-security.html), file secret store).

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

Requires CP 7.4 or later (the script exits with code `111` otherwise): the local cluster runs in KRaft mode.

The gateway runs in Trial mode (no `GATEWAY_LICENSES`), image `confluentinc/confluent-gateway-for-cloud:1.4.0` (`CONFLUENT_GATEWAY_TAG` to override): "Maximum of 4 routes can be configured" (one here), no hot reload, and "Self-managed and Confluent Cloud routing require separate license grants. Trial mode enables both features automatically." ([Configure and Deploy Confluent Cloud Gateway](https://docs.confluent.io/cloud/current/cp-component/gateway/gateway-deploy.html)).

Nothing is created in Confluent Cloud except the topic `client-switchover-orders`, deleted at the end of the script.

## How to run

```bash
playground run -f client-switchover.sh
```

## What the script does

1. Starts the `ccloud` environment with a local single-node KRaft cluster (`broker1`) and the gateway (`gateway`), whose route `switchover-route` (`gateway:19092`) points to `broker1` (`gateway/gateway-onprem.yaml`: client SASL/PLAIN, `clusterAuth: none`).
2. Creates topic `client-switchover-orders` in both clusters: "The destination Kafka cluster must already have the topics that clients produce to and consume from."
3. Produces 10 records `before-switchover-*` through the gateway: they land in `broker1`, none in Confluent Cloud.
4. Reads the broker IDs advertised by the Confluent Cloud cluster (`kafka-broker-api-versions`) for the `nodeIdRanges` of its streaming domain (port-based broker identification), and writes `gateway/generated/gateway-ccloud.yaml` from `gateway/gateway-ccloud-template.yaml` plus the file secret store `gateway/generated/secrets/alice` (`<api key>:<api secret>`). `gateway/generated/` is gitignored and deleted by `stop.sh`.
5. Switches the route to the `ccloud` streaming domain: `playground container set-environment-variables -c gateway --env "GATEWAY_CONFIG_FILE: /opt/gateway/generated/gateway-ccloud.yaml"` recreates the container (Trial mode has no hot reload).
6. Produces 10 records `after-switchover-*` with the same client configuration: they land in Confluent Cloud, none in `broker1`; a consumer through the gateway reads them back.

## Limits

- Data replication is not part of the example: "Data replication must be set up outside of Confluent Gateway based on your requirements using tools like Cluster Linking." The records produced before the switchover stay in the local cluster. A link from Confluent Platform to Confluent Cloud needs a Dedicated, Enterprise or Freight destination cluster; [multi-data-center/confluent-gateway](../../multi-data-center/confluent-gateway) shows the switchover with a cluster link and a mirror topic promotion between two self-managed clusters.
- The client application runs `kafka-console-producer` / `kafka-console-consumer` in `broker1` (`playground topic produce|consume --bootstrap-server` is not available with the `ccloud` environment).
- `nodeIdRanges` is computed at run time: Confluent Cloud broker IDs are not guaranteed to be contiguous or stable, so a long-lived port-based route should cover a wider range, or use host-based broker identification (TLS keystore on the route, wildcard DNS).

# Client metrics (KIP-714)

## Objective

Quickly test [client metrics and observability](https://cwiki.apache.org/confluence/display/KAFKA/KIP-714%3A+Client+metrics+and+observability) (KIP-714): Kafka clients push their own metrics to the brokers, as asked by a client metrics subscription. On Confluent Platform the broker hands them to the Confluent telemetry reporter, which sends them to Control Center ([Configure Cluster for Control Center Client Monitoring](https://docs.confluent.io/control-center/current/clients/cluster-configuration.html)).

The subscriptions are managed with [`playground client-metrics`](https://kafka-docker-playground.io/#/playground%20client-metrics) (`create`, `list`, `describe`, `delete`), which wraps `kafka-client-metrics`.

## Requirements

* CP 8.0 or later (exit code 111, skipped, before)
* The plaintext environment, with Control Center (the script sets `ENABLE_CONTROL_CENTER=true`): the brokers of `environment/plaintext/docker-compose.yml` already have the configuration of the docs, and send what they receive to `prometheus-c3-v2`:

```yaml
KAFKA_CONFLUENT_TELEMETRY_EXTERNAL_CLIENT_METRICS_PUSH_ENABLED: "true"
KAFKA_CONFLUENT_TELEMETRY_EXTERNAL_CLIENT_METRICS_DELTA_TEMPORALITY: "false"
KAFKA_CONFLUENT_TELEMETRY_EXTERNAL_CLIENT_METRICS_SUBSCRIPTION_INTERVAL_MS_LIST: "60000"
KAFKA_CONFLUENT_TELEMETRY_EXTERNAL_CLIENT_METRICS_SUBSCRIPTION_METRICS_LIST: "org.apache.kafka.consumer.fetch.manager.fetch.latency.avg,…,org.apache.kafka.producer.request.total,org.apache.kafka.producer.topic.byte.rate"
```

* A client that supports KIP-714: the Java client 3.7.2 or later, librdkafka 2.6 or later (`enable.metrics.push`, true by default)

## How to run

```bash
playground run -f client-metrics<tab>
```

## What the script does

1. creates the subscription `kdp-producers`: the metrics `org.apache.kafka.producer.request.total` and `org.apache.kafka.producer.request.latency.avg`, every 5 seconds, for the clients with `client_id=kdp-producer`, and checks it in `playground client-metrics list`
2. produces 10 records per second for 4 minutes in the background, with a Java producer whose `client.id` is `kdp-producer` (`playground topic produce --background --producer-property client.id=kdp-producer`)
3. waits until the producer metrics of `kdp-producer` are in the Prometheus of Control Center (`/api/v1/series` of `prometheus-c3-v2`, queried from the `connect` container). The broker labels each series with the client that pushed it:

   ```text
   org_apache_kafka_producer_record_queue_time_avg client_id=kdp-producer instance=5NsIBbKTRuuC4EAkNtdUIw software=apache-kafka-java 8.4.1-ce principal=ANONYMOUS
   ```

   (labels `client_external_client_id`, `client_external_client_instance_id`, `client_software_name`, `client_software_version`, `client_external_principal`, `client_external_client_source_address`)
4. stops the producer, deletes the subscription and checks it is gone

The brokers also have a default subscription (`confluent.telemetry.external.client.metrics.subscription.*`, every 60 seconds, listed as `default-0`): every Java client pushes, including the ones of Control Center and connect, and their series are in Prometheus too. The broker logs `WARN No client metrics available in request, skipping export (io.confluent.telemetry.emitter.ClientMetricsTelemetryExporter)` for a push with no metric to export: it does not mean that nothing works.

## Use it in a repro

```bash
# subscriptions
playground client-metrics list
playground client-metrics describe

# a subscription for one client, every 10 seconds
playground client-metrics create --name my-app --metric org.apache.kafka.producer. --metric org.apache.kafka.consumer. --interval-ms 10000 --match client_id=my-app

# the pushes answered by the broker, and the clients that pushed
playground get-jmx-metrics -c broker --mbean "kafka.server:type=client-metrics*"

playground client-metrics delete --name my-app
```

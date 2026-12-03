# Control Center alerts (Prometheus, Alertmanager)

## Objective

Quickly test the [alerts of Control Center](https://docs.confluent.io/control-center/current/alerts/concepts.html) (next-gen, the version included with Confluent Platform 8.0 and later): an alerting rule evaluated by the Prometheus of Control Center, an alert that fires when a broker stops (under replicated partitions), seen in its Alertmanager, then resolved when the broker comes back.

## Requirements

* CP 8.0 or later (the script exits with code 111, skipped, before): "This documentation covers Control Center, the version included with Confluent Platform 8.0 and later" ([Control Center overview](https://docs.confluent.io/control-center/current/overview.html))
* the plaintext environment with 3 brokers and Control Center (the script sets `ENABLE_KAFKA_NODES` and `ENABLE_CONTROL_CENTER`)

## How Control Center, Prometheus and Alertmanager fit together

* Control Center writes the triggers of its UI as Prometheus alerting rules (`CONTROL_CENTER_PROMETHEUS_RULES_FILE`, `trigger_rules-generated.yml`) and the actions as Alertmanager receivers (`CONTROL_CENTER_ALERTMANAGER_CONFIG_FILE`, `alertmanager-generated.yml`)
* Prometheus (`cp-enterprise-prometheus`) evaluates the rules on the metrics that the telemetry reporter of the brokers pushes to it (OTLP), and sends the alerts to Alertmanager (`cp-enterprise-alertmanager`), which runs the actions
* the only documented REST API of the alerts is `GET /2.0/alerts/history` ([Control Center Alerts REST API](https://docs.confluent.io/control-center/current/alerts/rest.html)): triggers and actions are created in the UI. The example defines its alerting rule in a Prometheus rule file instead (`playground-alert-rules.yml`), on the metric of the "Under replicated topic partitions" cluster trigger

The start scripts of the Prometheus and Alertmanager images ignore their arguments (the `--config.file` of a compose `command:`) and read `$CONFIG_PATH/prometheus-generated.yml` and `$CONFIG_PATH/alertmanager-generated.yml`, by default the files of the image (`/etc/confluent-control-center`): Prometheus then sends its alerts to `localhost:9093`, where nothing listens (Alertmanager is another container), and never reads the triggers that Control Center writes. The environments of the playground wire them like the [cp-all-in-one](https://github.com/confluentinc/cp-all-in-one/blob/8.2.0-post/cp-all-in-one/docker-compose.yml) of Confluent: one config folder shared by the 3 containers (`environment/plaintext/control-center-v2-config-run/`, a fresh copy of [`control-center-v2-config/`](../../environment/plaintext/control-center-v2-config) at each start, as Control Center writes in it) and `CONFIG_PATH: /mnt/config` on Prometheus and Alertmanager, with a `prometheus-generated.yml` that sends the alerts to `alertmanager-c3-v2:9093`, evaluates the rules every 15 seconds and loads the `playground-*-rules.yml` files of the folder. So the triggers created in the Control Center UI fire in every environment.

`docker-compose.plaintext.yml` of the example only mounts its alerting rule (`playground-alert-rules.yml`) in that folder, and makes the brokers push their metrics every 10 seconds instead of 60, so that the alert fires sooner.

## How to run

```bash
playground run -f control-center-alerts<tab>
```

## What the script does

1. checks that Prometheus loaded the rule `PlaygroundUnderReplicatedPartitions` (`/api/v1/rules`) and sends its alerts to `alertmanager-c3-v2:9093` (`/api/v1/alertmanagers`)
2. creates topic `orders` (3 partitions, 3 replicas) and checks that no alert is active while the 3 brokers run
3. stops broker 3 and waits for the alert in Alertmanager: `playground control-center alerts --name PlaygroundUnderReplicatedPartitions --wait-for active`

   ```text
   ✅ alert PlaygroundUnderReplicatedPartitions is active
   NAME                                 STATE   STARTS AT                 SUMMARY
   PlaygroundUnderReplicatedPartitions  active  2026-12-01T13:25:24.477Z  under replicated partitions in cluster MkU3OEVBNTcwNTJENDM2Qk: 113
   ```

   (within 20 seconds of the stop in the local runs; the count includes the partitions of the internal topics with a replica on broker 3)
4. starts broker 3 and waits until the alert is resolved: `--wait-for resolved` (about 15 seconds after the broker was back in sync in the local runs)

The alerts of the triggers created in the Control Center UI also show in the alert history of Control Center (`GET /2.0/alerts/history`); the rule of the example does not, as it is not a trigger of Control Center.

## Use it in a repro

```bash
# the active alerts of the Alertmanager of Control Center, or wait for one
playground control-center alerts
playground control-center alerts --name <alert> --wait-for active --max-wait 300
playground control-center alerts --name <alert> --wait-for resolved

# the rules and the alerts of Prometheus
playground container exec -c connect --command "curl -s http://prometheus-c3-v2:9090/api/v1/rules"
playground container exec -c connect --command "curl -s http://prometheus-c3-v2:9090/api/v1/alerts"
```

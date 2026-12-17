# MQTT Proxy



## Objective

Quickly test [MQTT proxy](https://docs.confluent.io/platform/current/kafka-mqtt/intro.html): a `mosquitto_pub` client publishes to the MQTT topic `car/engine/temperature`, and MQTT Proxy writes the message to the Kafka topic `temperature` (`KAFKA_MQTT_TOPIC_REGEX_LIST: "temperature:.*temperature"`).

> [!NOTE]
> MQTT Proxy was removed in CP 8.0. With CP 8+ (the default), the examples run its last release, `cp-kafka-mqtt:7.9.11`, next to CP 8+ brokers. With `--tag` 7.x, the proxy uses the same version as the brokers. Set `MQTT_PROXY_TAG` to pick another proxy version.

## How to run

Without authentication:

```bash
playground run -f mqtt-proxy<tab>
```

With SASL/PLAIN authentication of the MQTT clients (`PropertyFileLoginModule`, users in [password-file](password-file)): the script checks that a wrong password is refused (`Connection Refused: bad user name or password.`) before publishing with the right one.

```bash
playground run -f mqtt-proxy-sasl-plaintext<tab>
```

## Details of what the script is doing

Wait for MQTT Proxy to be started

```bash
playground container logs --container mqtt-proxy --wait-for-log "Kafka-MQTT started" --max-wait 120
```

Send a message to the MQTT topic `car/engine/temperature`

```bash
playground container exec --container mosquitto --command 'mosquitto_pub -h mqtt-proxy -p 1883 -t "car/engine/temperature" -q 2 -m "190F"' --shell sh
```

Verify the message landed in the Kafka topic `temperature`

```bash
playground topic consume --topic temperature --min-expected-messages 1 --timeout 60
```

Results:

```
CreateTime:2026-12-17 10:03:35.069|Partition:0|Offset:0|Headers:kafka.mqtt.dup:false,kafka.mqtt.qos.level:2,kafka.mqtt.retain:false,kafka.mqtt.packet.id:1|Key:car/engine/temperature|Value:190F
```

The MQTT topic becomes the record key, and the MQTT QoS, retain and duplicate flags become `kafka.mqtt.*` headers.

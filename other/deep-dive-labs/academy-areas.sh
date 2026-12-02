#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh
source ${DIR}/lab-utils.bash
# lab of the Schema Registry, ksqlDB, Python client, Kafka Streams, subject naming strategy, pull query and late records
# exercises of https://kafka-docker-playground.io/#/academy (the 🌊 Streams, SR & Non-Java support area): runs their
# reproduction models and asserts the symptom each exercise is about, then the fix the page gives. The 🔐 Platform,
# Security & Cloud Infra exercises are in academy-security.sh (one lab of both took 56 min on docker and more than the
# 60 min limit of a CI script on podman)
lab_require_plaintext
academy="${DIR}/../../academy"

function run_model () {
    lab_run bash -c "cd '$academy/$1' && bash '$2'"
}

log "Exercise: Schema Registry, the new version of the producer is refused"
run_model environment-plaintext schema-registry-repro-000026-producer-refused-incompatible-schema.sh
lab_expect_contains "Schema being registered is incompatible with an earlier schema for subject \"customers-value\""
lab_expect_contains "🎓 why it is refused, field by field: playground schema check-compatibility --subject customers-value"
lab_run playground schema check-compatibility --subject customers-value << 'EOF'
{"type": "record", "namespace": "com.example", "name": "Customer", "fields": [{"name": "name", "type": "string"}, {"name": "email", "type": "string"}, {"name": "loyalty_tier", "type": "string"}]}
EOF
lab_expect_contains "READER_FIELD_MISSING_DEFAULT_VALUE: The field 'loyalty_tier'"
lab_run playground topic produce -t customers --nb-messages 3 << 'EOF'
{"type": "record", "namespace": "com.example", "name": "Customer", "fields": [{"name": "name", "type": "string"}, {"name": "email", "type": "string"}, {"name": "loyalty_tier", "type": "string", "default": "standard"}]}
EOF
lab_expect_contains "📤 produced 3 records to topic customers"

log "Exercise: ksqlDB, the new table stays empty"
run_model environment-plaintext ksqldb-repro-000027-ksqldb-table-stays-empty.sh
lab_expect_not_contains "|product-1" "the table is empty"
lab_run playground ksqldb wait --source SALES
lab_expect_contains "processed none of the records already in its input"
lab_run playground ksqldb sql << 'EOF'
DROP TABLE SALES DELETE TOPIC;
SET 'auto.offset.reset' = 'earliest';
CREATE TABLE sales AS SELECT product, SUM(amount) AS total FROM orders GROUP BY product EMIT CHANGES;
EOF
lab_run playground ksqldb wait --source SALES
lab_expect_contains "✅ the queries writing to SALES are RUNNING and have no lag"
lab_run playground ksqldb sql <<< "SELECT * FROM sales;"
lab_expect_contains "product-6"

log "Exercise: Python client, the producer cannot connect"
python_conf="$academy/environment-sasl-plain/client-python-000030/client.properties"
cp "$python_conf" "$python_conf.lab"
trap 'mv -f "$python_conf.lab" "$python_conf" 2>/dev/null || true' EXIT
run_model environment-sasl-plain python-repro-000030-python-producer-cannot-connect.sh
lab_expect_contains "Disconnected: connection closed by peer"
lab_expect_contains "Only 0 records out of 5 were delivered"
cat >> "$python_conf" << 'EOF'
security.protocol=SASL_PLAINTEXT
sasl.mechanisms=PLAIN
sasl.username=client
sasl.password=client-secret
EOF
lab_run playground container exec -c client-python --command "python client.py produce orders /tmp/conf/client.properties 5"
lab_expect_contains "5 records were produced to topic orders"
mv -f "$python_conf.lab" "$python_conf"

log "Exercise: Kafka Streams, one application stopped on a bad record"
run_model other-kafka-streams streams-repro-000036-one-application-stops-on-poison-pill.sh
lab_expect_contains '{"key":"p3","offset":2}'
lab_expect_not_contains '{"key":"p4","offset"' "p4 never reaches the output of the stopped application"
lab_run playground streams status
lab_expect_contains "❌ streams: the client is ERROR since"
lab_expect_contains "❌ streams2: the client is ERROR since"
lab_expect_contains "❌ streams3: the client is ERROR since"
lab_expect_contains "🧪 Deserialization error"
lab_expect_not_contains "zombie" "a dead instance is not a second owner of its tasks"
# the dead instances stay members of the group until their session times out (45 s)
MAX_WAIT=120
CUR_WAIT=0
until playground consumer-group describe --group streams-serde-errors-fail-on-poison-pill 2>&1 | grep -q "has no active members"
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
    then
        logerror "❌ consumer group streams-serde-errors-fail-on-poison-pill still has members after $MAX_WAIT seconds"
        exit 1
    fi
done
lab_run playground consumer-group reset-offsets --group streams-serde-errors-fail-on-poison-pill --topic payments:2 --to-offset 3
lab_expect_contains "streams-serde-errors-fail-on-poison-pill payments        2          3"
lab_run playground container restart -c streams -c streams2 -c streams3
lab_run playground topic consume --topic payments-processed-fail-demo --min-expected-messages 4 --timeout 120
lab_expect_contains '"id": "p4"'

log "Exercise: Kafka Streams, the enriched orders of most customers never come out (topics not co-partitioned)"
run_model other-kafka-streams streams-repro-000038-join-loses-orders-topics-not-co-partitioned.sh
lab_expect_contains '{"key":"c2","value":'
lab_expect_not_contains '{"key":"c1","value":' "the order of c1 is lost"
lab_run playground streams status
lab_expect_contains "streams-join-copartition-demo reads topics with different partition counts (customers: 3, orders-by-customer: 6)"
lab_run playground topic delete --topic orders-by-customer
lab_run playground topic create --topic orders-by-customer --nb-partitions 3
lab_run playground container restart -c streams -c streams2 -c streams3
MAX_WAIT=120
CUR_WAIT=0
until playground streams status 2>&1 | grep -q "📐 Internal topic with the wrong number of partitions"
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
    then
        logerror "❌ no 📐 Internal topic with the wrong number of partitions after $MAX_WAIT seconds"
        exit 1
    fi
done
CUR_WAIT=0
until playground consumer-group describe --group streams-join-copartition-demo 2>&1 | grep -q "has no active members"
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
    then
        logerror "❌ consumer group streams-join-copartition-demo still has members after $MAX_WAIT seconds"
        exit 1
    fi
done
lab_run playground container exec -c broker --command "kafka-streams-application-reset --bootstrap-server broker:9092 --application-id streams-join-copartition-demo --input-topics customers,orders-by-customer --to-earliest"
lab_expect_contains "Deleting inferred internal topics [streams-join-copartition-demo-customers-STATE-STORE-0000000000-changelog]"
lab_run playground container restart -c streams -c streams2 -c streams3
CUR_WAIT=0
until [ "$(playground streams status --json 2>/dev/null | jq '[.applications[] | select(.application_id == "streams-join-copartition-demo") | .instances[] | select(.state == "RUNNING")] | length')" == "3" ]
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
    then
        logerror "❌ streams-join-copartition-demo is not RUNNING $MAX_WAIT seconds after the reset"
        exit 1
    fi
done
for customer in c1 c2 c3
do
    playground topic produce --topic orders-by-customer --nb-messages 1 --key $customer --value "{\"order_id\":\"y-$customer\",\"product\":\"p1\"}" --value-format raw > /dev/null
done
lab_run playground topic consume --topic orders-by-customer-enriched --min-expected-messages 4 --timeout 60
lab_expect_contains 'y-c1'
lab_expect_contains 'y-c3'
lab_run playground streams status
lab_expect_not_contains "reads topics with different partition counts" "co-partitioned now"

log "Exercise: ksqlDB, the lookup of one customer is refused (a table not materialized)"
run_model environment-plaintext ksqldb-repro-000043-pull-query-refused-table-not-materialized.sh
lab_expect_contains "table isn't queryable"
lab_expect_contains "🔎 a table declared on a topic (CREATE TABLE … WITH (KAFKA_TOPIC=…)) has no state store"
lab_run playground ksqldb sql << 'EOF'
DROP TABLE customers;
CREATE SOURCE TABLE customers (id VARCHAR PRIMARY KEY, name VARCHAR, tier VARCHAR) WITH (KAFKA_TOPIC='customers', VALUE_FORMAT='JSON');
EOF
sleep 10
lab_run playground ksqldb sql <<< "SELECT * FROM customers WHERE id = 'c1';"
lab_expect_contains "customer c1"

log "Exercise: Schema Registry, the sink fails with Schema not found (subject naming strategy)"
run_model connect-connect-jdbc-postgresql-sink postgres-sink-repro-000041-sink-schema-not-found-subject-name-strategy.sh
lab_expect_contains "Error retrieving Avro value schema version for id"
lab_run playground connector diagnose --connector postgres-sink
lab_expect_contains "🔎 the converter looks the version of schema id 2 up in the subject of its own naming strategy"
lab_run playground schema describe --id 2
lab_expect_contains "com.acme.Order v1"
playground connector create-or-update --connector postgres-sink << 'EOF'
{
  "connector.class": "io.confluent.connect.jdbc.JdbcSinkConnector",
  "tasks.max": "1",
  "connection.url": "jdbc:postgresql://postgres/postgres?user=myuser&password=mypassword&ssl=false",
  "topics": "orders",
  "auto.create": "true",
  "auto.evolve": "true",
  "value.converter": "io.confluent.connect.avro.AvroConverter",
  "value.converter.schema.registry.url": "http://schema-registry:8081",
  "value.converter.value.subject.name.strategy": "io.confluent.kafka.serializers.subject.RecordNameStrategy"
}
EOF
lab_run playground db wait-for-rows --table orders --min-expected-rows 10
lab_expect_contains "contains 10 rows"
# the page: a connector reading the topic from the beginning with RecordNameStrategy fails on the old records (id 1)
set +e
playground connector create-or-update --connector postgres-sink-replay << 'EOF'
{
  "connector.class": "io.confluent.connect.jdbc.JdbcSinkConnector",
  "tasks.max": "1",
  "connection.url": "jdbc:postgresql://postgres/postgres?user=myuser&password=mypassword&ssl=false",
  "topics": "orders",
  "table.name.format": "orders_replay",
  "auto.create": "true",
  "auto.evolve": "true",
  "value.converter": "io.confluent.connect.avro.AvroConverter",
  "value.converter.schema.registry.url": "http://schema-registry:8081",
  "value.converter.value.subject.name.strategy": "io.confluent.kafka.serializers.subject.RecordNameStrategy"
}
EOF
set -e
sleep 10
lab_run playground connector status --connector postgres-sink-replay
lab_expect_contains "FAILED"
lab_run playground connector diagnose --connector postgres-sink-replay
lab_expect_contains "schema id 1"

log "Exercise: Kafka Streams, the minute counts of one sensor miss the readings of a network outage (late records)"
run_model other-kafka-streams streams-repro-000045-windowed-counts-miss-late-readings.sh
lab_expect_contains '{"key":"sensor-b@2026-01-01T00:00:00Z","value":2}'
lab_expect_contains '{"key":"sensor-c@2026-01-01T00:00:00Z","value":3}'
lab_run playground streams status
lab_expect_contains "⏰ Late record dropped (its window is closed) x3"
# the fix of the page: a grace period of 3 minutes (the config of the application, put back at the end)
windowed_conf="$academy/../other/kafka-streams/config/windowed.properties"
cp "$windowed_conf" "$windowed_conf.lab"
trap 'mv -f "$windowed_conf.lab" "$windowed_conf" 2>/dev/null || true' EXIT
sed -i.bak 's/^app.window.grace.ms=30000/app.window.grace.ms=180000/' "$windowed_conf" && rm -f "$windowed_conf.bak"
lab_run playground container restart -c streams -c streams2 -c streams3
for container in streams streams2 streams3
do
    playground container logs --container $container --wait-for-log "Application state transition from REBALANCING to RUNNING" --max-wait 120 > /dev/null
done
T0=1767225600000
for reading in sensor-a:600 sensor-b:605 sensor-a:610 sensor-b:615 sensor-a:620 sensor-a:670 sensor-a:700 sensor-a:730 sensor-b:625 sensor-b:635 sensor-b:645 sensor-a:900
do
    playground topic produce --topic windowed-input --nb-messages 1 --key "${reading%%:*}" --value "{\"ts\":$(( T0 + ${reading##*:} * 1000 )),\"value\":1}" --value-format raw > /dev/null
done
sleep 15
# DEBUG (throwaway branch debug-academy-podman): retention deletes the 2026-01-01 records? config seen by the app?
echo "DEBUGACAD $(date +%T) grace seen by streams: $(docker exec streams grep grace /etc/kafka-streams/streams.properties 2>&1)"
docker exec broker kafka-get-offsets --bootstrap-server broker:9092 --topic windowed-output 2>&1 | sed 's/^/DEBUGACAD offsets end windowed-output: /'
docker exec broker kafka-get-offsets --bootstrap-server broker:9092 --topic windowed-output --time -2 2>&1 | sed 's/^/DEBUGACAD offsets start windowed-output: /'
docker exec broker kafka-get-offsets --bootstrap-server broker:9092 --topic windowed-input --time -2 2>&1 | sed 's/^/DEBUGACAD offsets start windowed-input: /'
docker logs broker 2>&1 | grep -E "windowed-(input|output)" | grep -iE "retention|delet|roll" | tail -20 | sed 's/^/DEBUGACAD broker: /'
docker logs --tail 40 streams 2>&1 | sed 's/^/DEBUGACAD streams: /'
lab_run playground topic consume --topic windowed-output
lab_expect_contains "Key:sensor-b@2026-01-01T00:10:00Z|Value:5"
mv -f "$windowed_conf.lab" "$windowed_conf"

log "✅ academy areas lab (🌊 Streams, SR & Non-Java): the exercises behave as the page says"

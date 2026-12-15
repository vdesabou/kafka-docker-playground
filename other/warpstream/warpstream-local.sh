#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example replaces the broker of the plaintext environment by a WarpStream agent"
    exit 111
fi

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# credentials of MinIO, for playground storage (the agent gets them from docker-compose.plaintext.yml)
export AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE
export AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI7K7MDENG8bPxRfiCYEXAMPLEKEY

log "🌀 The broker container runs a WarpStream agent in local mode, not Confluent Server"
playground container logs -c broker --no-follow --tail all 2>/dev/null | grep -A1 -E "WarpStream Kafka|Kafka protocol port" | head -4 || true

log "Step 1: a console producer and consumer with Avro and Schema Registry (its _schemas topic is in WarpStream)"
playground topic create --topic customers --nb-partitions 3
playground topic produce --topic customers --nb-messages 100 << 'EOF'
{
  "type": "record",
  "namespace": "com.github.vdesabou",
  "name": "Customer",
  "fields": [
    {"name": "id", "type": "long"},
    {"name": "name", "type": "string"},
    {"name": "email", "type": "string"},
    {"name": "city", "type": "string"}
  ]
}
EOF
playground topic consume --topic customers --min-expected-messages 100 --timeout 60 --max-messages 3
playground schema get --subject customers-value

log "Step 2: a Datagen source connector, on a Connect worker whose internal topics are in WarpStream"
playground connector create-or-update --connector datagen-orders << EOF
{
    "connector.class": "io.confluent.kafka.connect.datagen.DatagenConnector",
    "kafka.topic": "orders",
    "quickstart": "orders",
    "key.converter": "org.apache.kafka.connect.storage.StringConverter",
    "value.converter": "io.confluent.connect.avro.AvroConverter",
    "value.converter.schema.registry.url": "http://schema-registry:8081",
    "max.interval": 1,
    "iterations": "1000",
    "tasks.max": "1"
}
EOF

wait_for_datagen_connector_to_inject_data "orders" "1"
playground topic consume --topic orders --min-expected-messages 1000 --timeout 60 --max-messages 3

log "Topics of the WarpStream cluster, with the internal topics of Connect (connect-configs, connect-offsets, connect-status) and Schema Registry (_schemas)"
playground get-topic-list

log "Step 3: the agent wrote the data as files in the MinIO bucket (under the warpstream/ prefix)"
if ! playground storage wait-for-objects --url "s3://warpstream/warpstream" --endpoint http://minio:9000 --min-expected-objects 1 --max-wait 120
then
    logerror "❌ no file of the WarpStream agent in the bucket warpstream"
    playground container logs -c broker --no-follow --tail 50
    exit 1
fi
playground storage ls --url "s3://warpstream/warpstream" --endpoint http://minio:9000 --max-objects 10

log "✅ Kafka clients, Schema Registry and Kafka Connect ran against WarpStream, with the data in MinIO"

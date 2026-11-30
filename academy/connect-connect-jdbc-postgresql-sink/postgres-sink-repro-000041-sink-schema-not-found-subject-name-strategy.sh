#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "10.7.99"
then
     logwarn "minimal supported connector version is 10.8.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.repro-000041-sink-schema-not-found-subject-name-strategy.yml"

log "Creating JDBC PostgreSQL sink connector"
playground connector create-or-update --connector postgres-sink  << EOF
{
  "connector.class": "io.confluent.connect.jdbc.JdbcSinkConnector",
  "tasks.max": "1",
  "connection.url": "jdbc:postgresql://postgres/postgres?user=myuser&password=mypassword&ssl=false",
  "topics": "orders",
  "auto.create": "true",
  "auto.evolve": "true"
}
EOF

log "Sending 5 orders"
playground topic produce -t orders --nb-messages 5 << 'EOF'
{
  "type": "record",
  "namespace": "com.acme",
  "name": "Order",
  "fields": [
    {"name": "id", "type": "int"},
    {"name": "product", "type": "string"},
    {"name": "quantity", "type": "int"},
    {"name": "price", "type": "float"}
  ]
}
EOF
playground db wait-for-rows --table orders --min-expected-rows 5

# 💥 the producer team wants several event types in the topic: they switch to RecordNameStrategy (the subject of a
# schema is its record name, com.acme.Order, instead of orders-value), and add an optional field
log "A new version of the producer sends 5 more orders"
playground topic produce -t orders --nb-messages 5 --value-subject-name-strategy RecordNameStrategy << 'EOF'
{
  "type": "record",
  "namespace": "com.acme",
  "name": "Order",
  "fields": [
    {"name": "id", "type": "int"},
    {"name": "product", "type": "string"},
    {"name": "quantity", "type": "int"},
    {"name": "price", "type": "float"},
    {"name": "note", "type": ["null", "string"], "default": null}
  ]
}
EOF

sleep 15
log "The connector:"
playground connector status --connector postgres-sink || true

#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# this exercise is about RBAC (Confluent Server authorizer, MDS, LDAP users): it needs the rbac-sasl-plain environment
playground start-environment --environment rbac-sasl-plain --docker-compose-override-file "${PWD}/docker-compose.rbac-sasl-plain.repro-000048-sink-denied-on-subject-schema-registry.yml"

log "Avro invoices, schema in subject invoices-value"
playground topic produce -t invoices --nb-messages 5 << 'EOF'
{
  "type": "record",
  "namespace": "com.acme",
  "name": "Invoice",
  "fields": [
    {"name": "id", "type": "int"},
    {"name": "amount", "type": "double"}
  ]
}
EOF

# the ticket of the payments team: "appSA must read the topic invoices, as the consumer group of the connector". The
# connector also reads the schemas of the records, with its own credentials for Schema Registry
log "Role bindings of appSA, as requested in the ticket"
playground rbac role-binding create --principal User:appSA --role DeveloperRead --resource Topic:invoices
playground rbac role-binding create --principal User:appSA --role DeveloperRead --resource Group:connect-invoices-sink

log "Creating the FileStream sink connector, running as appSA, Avro values"
set +e
playground connector create-or-update --connector invoices-sink << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "invoices",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "io.confluent.connect.avro.AvroConverter",
     "value.converter.schema.registry.url": "http://schema-registry:8081",
     "value.converter.basic.auth.credentials.source": "USER_INFO",
     "value.converter.basic.auth.user.info": "appSA:appSA",
     "principal.service.name": "appSA",
     "principal.service.password": "appSA"
}
EOF
set -e
sleep 15
playground connector status --connector invoices-sink || true

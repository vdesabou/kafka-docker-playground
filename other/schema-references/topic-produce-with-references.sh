#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# Schema references (https://docs.confluent.io/platform/current/schema-registry/fundamentals/serdes-develop/index.html#schema-references)
# with 'playground topic produce --reference', for avro, json schema and protobuf:
#   1. a Customer value schema that uses an Address and an Email schema, in the three formats
#   2. nested references: Order -> Shipping -> Country (a reference that uses another reference)
#   3. a new version of a reference: Shipping v2, and the value schema registered again with it
#   4. a FileStream sink per format: the Connect converters resolve the references from the schema id of the records

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# check_references <subject> <expected references>: the references (name vversion, comma separated) of the latest
# version of <subject>
function check_references () {
    subject="$1"
    expected="$2"
    actual=$(playground --output-level ERROR schema describe --subject "$subject" --json | jq -r '[.versions[] | select(.deleted | not)] | last | .references | map("\(.name) v\(.version)") | join(",")')
    if [ "$actual" != "$expected" ]
    then
        logerror "❌ subject $subject: expected references $expected, got $actual"
        playground schema describe --subject "$subject"
        exit 1
    fi
    log "✅ subject $subject is registered with references $actual"
}

log "🖇️ 1. Customer uses Address and Email: one --reference per referenced schema, in the three formats"

log "Avro: each reference is registered in a subject named after its full name (namespace.name), the name the value schema uses"
playground topic produce --topic customer-avro --nb-messages 10 \
    --value @predefined-schemas/avro/schema-reference/customer.avsc \
    --reference @predefined-schemas/avro/schema-reference/address.avsc \
    --reference @predefined-schemas/avro/schema-reference/email.avsc

log "JSON Schema: each reference is registered in a subject named after its \$id, the value of the \$ref in the value schema"
playground topic produce --topic customer-json-schema --nb-messages 10 \
    --value @predefined-schemas/json-schema/schema-reference/customer.json \
    --reference @predefined-schemas/json-schema/schema-reference/address.json \
    --reference @predefined-schemas/json-schema/schema-reference/email.json

log "Protobuf: each reference is registered in a subject named after the import of the value schema (import \"address.proto\")"
playground topic produce --topic customer-protobuf --nb-messages 10 \
    --value @predefined-schemas/protobuf/schema-reference/customer.proto \
    --reference @predefined-schemas/protobuf/schema-reference/address.proto \
    --reference @predefined-schemas/protobuf/schema-reference/email.proto

check_references customer-avro-value "io.confluent.playground.Address v1,io.confluent.playground.Email v1"
check_references customer-json-schema-value "address.schema.json v1,email.schema.json v1"
check_references customer-protobuf-value "address.proto v1,email.proto v1"

log "The records are read back with the schema id they carry: the consumer gets the references from Schema Registry"
playground topic consume --topic customer-avro --min-expected-messages 10 --timeout 60
playground topic consume --topic customer-json-schema --min-expected-messages 10 --timeout 60
playground topic consume --topic customer-protobuf --min-expected-messages 10 --timeout 60

log "🖇️ 2. Nested references: Order uses Shipping, which uses the Country enum. Pass the references in dependency order:"
log "   Shipping is registered with its own reference to Country"
playground topic produce --topic orders --nb-messages 10 \
    --value "${DIR}/schemas/order.avsc" \
    --reference "${DIR}/schemas/country.avsc" \
    --reference "${DIR}/schemas/shipping.avsc"

check_references io.confluent.examples.shipping.Shipping "io.confluent.examples.shipping.Country v1"
check_references orders-value "io.confluent.examples.shipping.Country v1,io.confluent.examples.shipping.Shipping v1"

log "🖇️ 3. A new version of a reference: Shipping v2 adds an optional tracking_number"
log "   the value schema is unchanged, but it is registered again as a new version that references Shipping v2"
playground topic produce --topic orders --nb-messages 10 \
    --value "${DIR}/schemas/order.avsc" \
    --reference "${DIR}/schemas/country.avsc" \
    --reference "${DIR}/schemas/shipping-v2.avsc"

check_references orders-value "io.confluent.examples.shipping.Country v1,io.confluent.examples.shipping.Shipping v2"

log "Versions, references and 'referenced by' of the subjects"
playground schema describe --subject orders-value
playground schema describe --subject io.confluent.examples.shipping.Shipping

log "The 10 records of each version are read back, with tracking_number for the second ones"
playground topic consume --topic orders --min-expected-messages 20 --timeout 60

log "🖇️ 4. A FileStream sink per format: the converter resolves the references from the schema id of each record"
for format in avro json-schema protobuf
do
    case "$format" in
        avro) converter="io.confluent.connect.avro.AvroConverter" ;;
        json-schema) converter="io.confluent.connect.json.JsonSchemaConverter" ;;
        protobuf) converter="io.confluent.connect.protobuf.ProtobufConverter" ;;
    esac
    playground connector create-or-update --connector filestream-sink-$format << EOF
{
    "tasks.max": "1",
    "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
    "topics": "customer-$format",
    "file": "/tmp/customer-$format.txt",
    "key.converter": "org.apache.kafka.connect.storage.StringConverter",
    "value.converter": "$converter",
    "value.converter.schema.registry.url": "http://schema-registry:8081"
}
EOF
done

for format in avro json-schema protobuf
do
    log "Verify the 10 customer-$format records were written by the sink (Struct with the nested address and email)"
    nb=0
    for i in $(seq 1 30)
    do
        nb=$(playground --output-level ERROR container exec --container connect --command "cat /tmp/customer-$format.txt 2> /dev/null | wc -l" | tr -d ' \r')
        if [ "${nb:-0}" -ge 10 ]
        then
            break
        fi
        sleep 2
    done
    playground container exec --container connect --command "head -3 /tmp/customer-$format.txt"
    if [ "${nb:-0}" -lt 10 ]
    then
        logerror "❌ filestream-sink-$format wrote ${nb:-0} records instead of 10"
        playground connector status --connector filestream-sink-$format
        exit 1
    fi
    log "✅ filestream-sink-$format wrote $nb records"
done

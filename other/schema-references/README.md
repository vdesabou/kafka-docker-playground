# Schema references

## Objective

Quickly test [Schema references](https://docs.confluent.io/platform/current/schema-registry/fundamentals/serdes-develop/index.html#schema-references).

## How to run

Simply run:

```
$ just use <playground run> command and search for topic-produce-with-references.sh in this folder
```

## Scripts

| Script | What it shows |
| --- | --- |
| `topic-produce-with-references.sh` | `playground topic produce --reference` in Avro, JSON Schema and Protobuf, nested references, a new version of a reference, and Connect converters reading the records |
| `avro.sh`, `json-schema.sh`, `protobuf.sh` | the references and the value schema registered by hand with `playground schema register`, then records produced with `--value-schema-id` (`avro.sh`: several event types in one topic, a union of references) |

## topic-produce-with-references.sh

### 1. A value schema that uses other schemas, in the three formats

`Customer` uses `Address` and `Email` (predefined schemas in `scripts/cli/predefined-schemas/<format>/schema-reference/`).
Each `--reference` is registered in the subject named after it, which is also the name of the reference in the value
schema. The value schema is then produced with `value.refs`, so that the console producer registers it with its
references:

| Format | Name of the reference (and subject) | Used in the value schema as |
| --- | --- | --- |
| Avro | full name of the named type: `io.confluent.playground.Address` | `"type": "io.confluent.playground.Address"` |
| JSON Schema | `$id`: `address.schema.json` | `"$ref": "address.schema.json"` |
| Protobuf | import path: `address.proto` | `import "address.proto";` |

```bash
playground topic produce --topic customer-avro --nb-messages 10 \
    --value @predefined-schemas/avro/schema-reference/customer.avsc \
    --reference @predefined-schemas/avro/schema-reference/address.avsc \
    --reference @predefined-schemas/avro/schema-reference/email.avsc
```

The records are generated from the value schema with its references, and consumed back with
`playground topic consume`: the deserializer gets the references from Schema Registry with the schema id of the record.

### 2. Nested references

`Order` ([schemas/order.avsc](schemas/order.avsc)) uses `Shipping` ([schemas/shipping.avsc](schemas/shipping.avsc)), which
uses the `Country` enum ([schemas/country.avsc](schemas/country.avsc)). The references are passed in dependency order:
`Shipping` is registered with its own reference to `Country`.

```bash
playground topic produce --topic orders --nb-messages 10 \
    --value schemas/order.avsc \
    --reference schemas/country.avsc \
    --reference schemas/shipping.avsc
```

### 3. A new version of a reference

[schemas/shipping-v2.avsc](schemas/shipping-v2.avsc) adds an optional `tracking_number`. Producing again with it
registers `Shipping` v2, and `orders-value` gets a new version: the value schema text is the same, but its references now
point to `Shipping` v2. `playground schema describe` shows the versions, the references and the schemas that reference
a subject (a version that is referenced can't be deleted).

### 4. Connect converters

A FileStream sink per format (`AvroConverter`, `JsonSchemaConverter`, `ProtobufConverter`) writes the `customer-*` records
to a file: the converter resolves the references from the schema id of each record.

> [!NOTE]
> `JsonSchemaConverter` makes a property optional only when its schema accepts `null`: `street2` and `state` of
> `address.json` are `{"oneOf": [{"type": "null"}, {"type": "string"}]}`. With a plain `{"type": "string"}` left out of
> `required`, a record without the property fails the task with
> `DataException: Invalid value: null used for required field: "street2", schema type: STRING`, with or without
> references.

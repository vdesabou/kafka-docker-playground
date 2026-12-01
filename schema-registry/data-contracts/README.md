# How to use Data Contracts with Schema Registry

## Objective

This is an example of usage of Data Contracts:

- a CEL rule passed by the producer (`value.rule.set`), on topic `test-data-contracts`
- a data contract on `orders-value`, built with the playground CLI: the schema
  (`playground schema register --schema @data/order.avsc`), then metadata (`--metadata-property owner=OrdersTeam …`),
  then a rule set (`--rule-set @data/order_ruleset.json`: `message.totalPriceCents > 0`)
- `playground schema test-rules` checks records against the rules without producing them (a non-positive price
  fails `checkTotalPrice`), then the console producer shows the same verdict
- the current limits of REST Proxy and ksqlDB with data contracts

The override `docker-compose.plaintext.yml` sets `SCHEMA_REGISTRY_RESOURCE_EXTENSION_CLASS:
io.confluent.kafka.schemaregistry.rulehandler.RuleSetResourceExtension`: without it, the registry silently drops the
rules (`playground schema register` warns).

## Migration rules (`migration-rules.sh`)

An incompatible change (field `ssn` renamed to `socialSecurityNumber`) without breaking the consumers, with
[migration rules](https://docs.confluent.io/platform/current/schema-registry/fundamentals/data-contracts.html#migration-rules):

1. `playground schema set-compatibility --subject customers-value --compatibility BACKWARD --compatibility-group application.major.version`: only the schemas with the same `application.major.version` metadata are checked for compatibility
2. version 1 (`data/customer_v1.avsc`, `--metadata-property application.major.version=1`), and a record produced with it
3. version 2 (`data/customer_v2.avsc`) in the same major version is refused as incompatible. As a new major version (`application.major.version=2`) with the JSONata rules of `data/customer_migration_ruleset.json` it is accepted: `UPGRADE` renames `ssn` to `socialSecurityNumber`, `DOWNGRADE` does the opposite. A record is produced with version 2
4. three consumers read the 2 records:
   * not pinned: each record with its writer schema, one `ssn`, one `socialSecurityNumber`
   * `playground topic consume --deserializer-property use.latest.with.metadata=application.major.version=1`: both records with `ssn` (the record of version 2 goes through the `DOWNGRADE` rule)
   * `--deserializer-property use.latest.with.metadata=application.major.version=2`: both records with `socialSecurityNumber` (`UPGRADE`)

## Client-side field level encryption with a local KMS (`csfle-local-kms.sh`)

[CSFLE on Confluent Platform](https://docs.confluent.io/platform/current/security/protect-data/csfle/client-side.html)
(CP 8.0 or later), with the `local-kms` KMS type, so that it runs without cloud credentials:

* the override `docker-compose.plaintext.csfle.yml` adds the DEK Registry to Schema Registry:
  `SCHEMA_REGISTRY_RESOURCE_EXTENSION_CLASS: io.confluent.kafka.schemaregistry.rulehandler.RuleSetResourceExtension,io.confluent.dekregistry.DekRegistryResourceExtension`
* the field `creditCard` of `data/payment_pii.avsc` is tagged `"confluent:tags": [ "PII" ]`, and the rule set
  `data/payment_encrypt_ruleset.json` encrypts the `PII` fields (`"type": "ENCRYPT"`, `encrypt.kek.name`,
  `encrypt.kms.key.id`, `"encrypt.kms.type": "local-kms"`, `"onFailure": "ERROR,NONE"`)
* the local KMS key comes from the `LOCAL_SECRET` environment variable (`openssl rand -base64 16`), passed to the
  producer and the authorized consumer with `playground topic produce|consume --env LOCAL_SECRET=<secret>`

The script checks that the consumer with `LOCAL_SECRET` sees the credit card number in clear, and that a consumer
without it, or with another secret, gets the record with `creditCard` still encrypted.

⚠️ CSFLE on Confluent Platform needs a Confluent Enterprise license with the CSFLE Add-On, in `CSFLE_LICENSE`
(`playground secrets set CSFLE_LICENSE`: `playground run` then loads it; CI gets it from the repository secret of the
same name). `docker-compose.plaintext.csfle.yml` passes it to Schema Registry as `confluent.license` and
`confluent.license.addon.csfle` (the docs say both are the same key). Without it the script exits with code 111
(skipped). Without the licenses, Schema Registry refuses the schema with the ENCRYPT rule:

```json
{
  "error_code": 40201,
  "message": "Both enterprise and add-on CSFLE licenses are required."
}
```

## How to run

```bash
playground run -f start<tab>            # in this folder: CEL rules, metadata, REST Proxy and ksqlDB limits
playground run -f migration-rules<tab>
playground run -f csfle-local-kms<tab>
```

## Resources
- https://docs.confluent.io/platform/current/schema-registry/fundamentals/data-contracts.html#quick-start
- https://www.confluent.io/en-gb/blog/data-contracts-confluent-schema-registry/
- https://docs.confluent.io/platform/current/security/protect-data/csfle/client-side.html

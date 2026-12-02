# Stream Catalog on Confluent Cloud

## Objective

Quickly test the [Stream Catalog](https://docs.confluent.io/cloud/current/stream-governance/stream-catalog.html) of
Confluent Cloud: tag definitions, tags on a topic and on a field of its schema, business metadata definitions and
values, and searching entities by tag and by attribute value. Everything goes through the
[Stream Catalog REST API](https://docs.confluent.io/cloud/current/stream-governance/stream-catalog-rest-apis.html),
served by the Schema Registry endpoint of the environment, with the `playground topic tag` and
`playground topic business-metadata` commands.

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).
The catalog calls use the Schema Registry API key of the environment (`.ccloud/env.delta`), as the other
`playground topic` commands.

## How to run

```bash
playground run -f stream-catalog<tab>
```

## What the script does

Tag and business metadata definitions belong to the whole environment: the script gives them unique names
(`kdp_pii_<suffix>`, `kdp_gold_<suffix>`, `kdp_team_<suffix>`) and deletes them, with the topic and its schema, at the
end and on failure.

1. Creates topic `catalog_orders_<suffix>` and sends 5 Avro orders (`id`, `email`, `amount`): the schema is registered
   under subject `catalog_orders_<suffix>-value`.
2. Creates two tag definitions: `kdp_pii_<suffix>` for topics and schema fields
   (`playground topic tag create --entity-types kafka_topic,sr_field`), `kdp_gold_<suffix>` for topics.
3. Tags the topic with `kdp_gold_<suffix>` (`playground topic tag add --topic`) and the field `email` of its value
   schema with `kdp_pii_<suffix>` (`playground topic tag add --topic --field email`). A new topic or schema takes up to
   a minute to show up in the catalog: the script retries.
4. Checks the tags (`playground topic tag show`, with and without `--field`) and finds the topic and the field by tag
   (`playground topic tag search`, with `--fields` for schema fields).
5. Removes the tag of the field and checks it is gone.
6. Business metadata, only with the Stream Governance **Advanced** package (on Essentials the catalog answers
   `HTTP 403: Upgrade to Stream Governance Advanced package to access this API`: the script logs it and stops there,
   successfully):
   - a definition `kdp_team_<suffix>` with two string attributes, `teamName` and `slackChannel`
     (`playground topic business-metadata create --attribute teamName --attribute slackChannel`)
   - the values `teamName=payments`, `slackChannel=payments-oncall` on the topic
     (`playground topic business-metadata set`), shown, and the topic found by attribute value prefix
     (`playground topic business-metadata search --attribute teamName --value pay`)
   - `teamName` updated to `payments-eu` (the values exist: `set` sends a `PUT` instead of a `POST`), and the topic found
     with the new value

## Good to know

- Qualified names: a topic is `lsrc-xxx:lkc-xxx:<topic>`, a field of a schema is
  `lsrc-xxx:.:<schema id>:<namespace>.<record>.<field>` (`.` is the default schema context). `--verbose` on the
  `playground topic tag` / `business-metadata` commands prints the `curl` calls with the resolved names.
- A tag applies only to the entity types of its definition: tagging a field with a tag created for `kafka_topic` only
  fails. Tag definitions with attributes created through the API are not visible in the Cloud Console.
- Business metadata search is a prefix search on string attributes only, as `<definition>.<attribute>`.
- After a tag or business metadata is removed, the catalog can refuse to delete its definition (HTTP 409) for a
  minute: the cleanup retries.
- Tags can also be written inline in a schema (`"confluent:tags": ["PII"]` on a field): after an inline tag is applied,
  catalog tags of the schema are migrated into inline tags. This example uses catalog (external) tags only.

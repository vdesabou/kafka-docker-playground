# Academy: exercises on the ldap-authorizer-sasl-plain environment

Reproduction models of the [🧑‍🎓 Playground Academy](https://kafka-docker-playground.io/#/academy) that need Kafka ACLs
(`playground start-environment --environment ldap-authorizer-sasl-plain`: SASL/PLAIN, LDAP authorizer; `charlie` is in
no LDAP group, only its ACLs count):

| Model | Mistake | Exercise |
| --- | --- | --- |
| `ldap-authorizer-repro-000042-exactly-once-source-transactional-id-not-authorized.sh` | a source connector of a worker with `exactly.once.source.support=enabled`, as `charlie`, with ACLs on its topic and on the offsets topic, not on its transactional id | [the exactly-once source connector cannot use its transactional id](https://kafka-docker-playground.io/#/academy?id=acls-the-exactly-once-source-connector-cannot-use-its-transactional-id) |

The lab `other/deep-dive-labs/academy-security.sh` replays it and its fix every night.

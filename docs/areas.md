# 🗺️ Start from your area

The playground is best known for its connector examples, but most of it works for any Confluent Platform or
Confluent Cloud case: brokers, transactions, clients, Control Center, Schema Registry, ksqlDB, Flink, CFK, security,
network. Pick your area: each page lists the questions you get, the command or example that answers each one, the
deep dives to read, a support case reproduced in 3 commands, and the 🧑‍🎓 Academy exercises of the area (real issues to
reproduce and troubleshoot yourself).

| Area | Covers | Start here |
| --- | --- | --- |
| 🔗 Connect | self-managed and fully managed connectors, Kafka Connect, offsets and lag, the dead letter queue, plugin versions, customer configs, MQTT Proxy | [🔗 Connect](/area-connect.md), the 170+ self-managed and 100+ fully managed examples of [👾 Content](/content?id=🔗-connect) |
| 🖥️ Brokers, clients and observability | Kafka brokers, KRaft, replication, transactions, Java clients, Control Center, metrics | [🖥️ Brokers, clients and observability](/area-core-observability.md), its examples in [👾 Content](/content?id=🖥️-brokers-clients-and-observability) |
| 🌊 Streams, schemas and non-Java clients | Schema Registry, data governance (data contracts, CSFLE and CSPE client-side encryption, Stream Catalog), Tableflow, ksqlDB, Flink, Kafka Streams, .NET / JavaScript / Python / Go / Rust / C clients | [🌊 Streams, schemas and non-Java clients](/area-streams-schema-registry.md), its examples in [👾 Content](/content?id=🌊-streams-schemas-and-non-java-clients) |
| 🛡️ Platform, security and Cloud infra | CFK and cp-ansible (installs and day-2 operations), SASL / SSL / Kerberos / LDAP / RBAC / OAuth, certificates, connectivity to Confluent Cloud | [🛡️ Platform, security and Cloud infra](/area-platform-security.md), its examples in [👾 Content](/content?id=🛡️-platform-security-and-cloud-infra) |

> [!TIP]
> Don't know the command? Describe the symptom in your words: `playground find-command "<symptom>"` prints the 5 best
> commands with their deep dive, and `playground find-example "<words>"` the examples to start from. List the examples
> of an area with `playground find-example --category security` (or `broker`, `cfk`, `client`, `governance`). The full catalog
> is in [🧭 Which command do I need?](/which-command.md).

Every area uses the same workflow:

```bash
playground run -f <example or reproduction model> --tag <customer CP version> [--environment <customer security>]
# reproduce, change one thing, check again
playground repro bootstrap -f <example> -d "<case number> <short description>"   # turn it into a reproduction model
```

See [🛠 Reproduction models](/toolkit-reproduction-models.md) to share it with a colleague.

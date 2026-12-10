# Neo4j Sink connector

## Objective

Quickly test [Neo4j Connector for Confluent](https://neo4j.com/docs/kafka/current/sink/) as a sink, with the [Cypher strategy](https://neo4j.com/docs/kafka/current/sink/cypher/).

⚠️ Since version 5.1.0 the connector class is `org.neo4j.connectors.kafka.sink.Neo4jConnector` (it was `streams.kafka.connect.sink.Neo4jSinkConnector`), and the configuration keys changed: `neo4j.uri` (was `neo4j.server.uri`), `neo4j.authentication.type`, `neo4j.cypher.topic.<topic>` (was `neo4j.topic.cypher.<topic>`). See the [migration guide](https://neo4j.com/docs/kafka/current/migration/).

⚠️ On Confluent Platform 8.4, connector 6.1.0 or later is required: 6.0.1 and earlier (and 5.x up to 5.6.1) fail with `java.lang.NoClassDefFoundError: org/apache/kafka/common/utils/AppInfoParser`. The script exits with code 111 (skipped) for that combination.

## How to run

Simply run:

```bash
playground run -f neo4j-sink<tab>
```

Neo4j browser is available at [127.0.0.1:7474](http://127.0.0.1:7474) (authentication is disabled: choose "No authentication" in the connect form)

## Details of what the script is doing

Neo4j 5.26 (LTS, community edition) runs in a `neo4j` container, with authentication disabled (`NEO4J_AUTH: none`) to keep the example minimal. For basic authentication, set `NEO4J_AUTH: neo4j/<password>` and use `"neo4j.authentication.type": "BASIC"` with `neo4j.authentication.basic.username` and `neo4j.authentication.basic.password` in the connector configuration.

Sending 100 Avro messages (`name`, `surname`) to topic `my-topic`:

```bash
playground topic produce -t my-topic --nb-messages 100 << 'EOF'
{
     "type": "record",
     "namespace": "neo4j",
     "name": "person",
     "fields": [
          { "name": "name", "type": "string" },
          { "name": "surname", "type": "string" }
     ]
}
EOF
```

Creating the Neo4j Sink connector. The record value is bound as `__value` in the Cypher statement (and also as `event`, `neo4j.cypher.bind-value-as-event` being `true` by default):

```bash
playground connector create-or-update --connector neo4j-sink << EOF
{
     "connector.class": "org.neo4j.connectors.kafka.sink.Neo4jConnector",
     "tasks.max": "1",
     "topics": "my-topic",
     "neo4j.uri": "neo4j://neo4j:7687",
     "neo4j.authentication.type": "NONE",
     "neo4j.cypher.topic.my-topic": "MERGE (p:Person {name: __value.name, surname: __value.surname, from: 'AVRO'}) MERGE (f:Family {name: __value.surname}) MERGE (p)-[:BELONGS_TO]->(f)"
}
EOF
```

Waiting for the `Person` nodes, then verifying the data with `cypher-shell`:

```bash
playground container exec -c neo4j --command "cypher-shell" << 'EOF'
MATCH (p:Person)-[:BELONGS_TO]->(f:Family) RETURN p.name, p.surname, p.from, f.name LIMIT 10;
EOF
```

N.B: Control Center is reachable at [http://127.0.0.1:9021](http://127.0.0.1:9021])

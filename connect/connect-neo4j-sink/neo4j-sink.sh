#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# Neo4j Connector for Confluent 6.0.1 and earlier (and 5.x up to 5.6.1) use org.apache.kafka.common.utils.AppInfoParser,
# moved in Apache Kafka 4.4: NoClassDefFoundError on CP 8.4. Fixed in 6.1.0 (neo4j/neo4j-kafka-connector#898)
if version_gt $TAG_BASE "8.3.99" && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "6.0.99"
then
     logwarn "minimal supported connector version is 6.1.0 for CP 8.4"
     exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

log "Sending 100 Avro messages to topic my-topic"
playground topic produce -t my-topic --nb-messages 100 << 'EOF'
{
     "type": "record",
     "namespace": "neo4j",
     "name": "person",
     "fields": [
          {
               "name": "name",
               "type": "string"
          },
          {
               "name": "surname",
               "type": "string"
          }
     ]
}
EOF

# https://neo4j.com/docs/kafka/current/sink/cypher/
# the record value is bound as __value, and also as event (neo4j.cypher.bind-value-as-event, true by default)
log "Creating Neo4j Sink connector"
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

log "Waiting for the Person nodes in Neo4j"
MAX_WAIT=120
CUR_WAIT=0
nb_persons=0
while [ "$nb_persons" -lt 1 ]
do
     nb_persons=$(echo "MATCH (p:Person {from: 'AVRO'}) RETURN count(p);" | playground --output-level ERROR container exec -c neo4j --command "cypher-shell --format plain" 2>/dev/null | tail -1 | tr -dc '0-9')
     nb_persons=${nb_persons:-0}
     if [ "$nb_persons" -lt 1 ]
     then
          sleep 5
          CUR_WAIT=$(( CUR_WAIT+5 ))
          if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
          then
               logerror "❌ no Person node in Neo4j after $MAX_WAIT seconds"
               playground connector status --connector neo4j-sink
               exit 1
          fi
     fi
done
log "✅ $nb_persons Person nodes in Neo4j"

log "Verify data is present in Neo4j using cypher-shell CLI"
# playground container exec: docker exec on plaintext, kubectl exec in the neo4j pod on cfk
playground --output-level ERROR container exec -c neo4j --command "cypher-shell" > /tmp/result.log << 'EOF'
MATCH (p:Person)-[:BELONGS_TO]->(f:Family) RETURN p.name, p.surname, p.from, f.name LIMIT 10;
EOF
cat /tmp/result.log
grep "AVRO" /tmp/result.log

log "Neo4j browser is available at http://localhost:7474 (authentication disabled, \"No authentication\" in the connect form)"

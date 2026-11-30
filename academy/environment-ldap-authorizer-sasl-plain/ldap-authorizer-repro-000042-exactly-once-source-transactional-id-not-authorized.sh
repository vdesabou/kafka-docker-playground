#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# this exercise is about Kafka ACLs: it needs an environment with an ACL authorizer (LDAP authorizer, SASL/PLAIN)
playground start-environment --environment ldap-authorizer-sasl-plain --docker-compose-override-file "${PWD}/docker-compose.ldap-authorizer-sasl-plain.repro-000042-exactly-once-source-transactional-id-not-authorized.yml"

playground topic create --topic events

# the source connector writes as its own principal, charlie (in no LDAP group: only its ACLs count). The ACLs of the
# ticket "the connector can write to events": the topic, and the offsets topic of the worker (the offsets of an
# exactly-once source are written in the same transaction as its records)
log "ACLs of charlie, as requested in the ticket"
playground rbac acl create --principal User:charlie --operation WRITE --operation DESCRIBE --resource Topic:events
playground rbac acl create --principal User:charlie --operation WRITE --operation DESCRIBE --resource Topic:connect-offsets

log "The file the connector reads"
playground container exec -c connect --command "for i in 1 2 3 4 5; do echo \"event \$i\"; done > /tmp/events.txt"

log "Creating the FileStream source connector, exactly-once, as charlie"
set +e
playground connector create-or-update --connector events-source << EOF2
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSourceConnector",
     "file": "/tmp/events.txt",
     "topic": "events",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "exactly.once.support": "required",
     "producer.override.sasl.jaas.config": "org.apache.kafka.common.security.plain.PlainLoginModule required username=\"charlie\" password=\"charlie-secret\";"
}
EOF2
set -e
sleep 15
playground connector status --connector events-source || true

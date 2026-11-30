#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "5.99.99"
then
    logwarn "the cluster registry is available since CP 6.0"
    exit 111
fi

# always the rbac-sasl-plain environment (CI exports PLAYGROUND_ENVIRONMENT=plaintext for every test), like other/rbac-centralized-acls,
# except on cfk and ccloud
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]] || [[ "$PLAYGROUND_ENVIRONMENT" == "ccloud" ]]
then
    logwarn "this example needs the MDS and the LDAP users of the rbac-sasl-plain environment"
    exit 111
fi
PLAYGROUND_ENVIRONMENT="rbac-sasl-plain"

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}"

CLUSTER_NAME="playground-kafka"
TOPIC="registry-demo"
TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# produce 1 record to topic $2 as LDAP user $1 (its password is its name)
function produce_as () {
    user="$1"
    topic="$2"
    playground topic produce -t "$topic" --nb-messages 1 --producer-property "sasl.jaas.config=org.apache.kafka.common.security.plain.PlainLoginModule required username=\"$user\" password=\"$user\";" << 'EOF'
{"id": %g}
EOF
}

# role bindings are cached by the authorizer of the broker: retry for 30 seconds
function expect_produce_allowed () {
    user="$1"
    topic="$2"
    for i in $(seq 1 6)
    do
        if produce_as "$user" "$topic" > "$TMP_DIR/produce.log" 2>&1
        then
            log "✅ User:$user can write to $topic"
            return 0
        fi
        sleep 5
    done
    cat "$TMP_DIR/produce.log"
    logerror "❌ User:$user should be allowed to write to $topic"
    exit 1
}

function expect_produce_denied () {
    user="$1"
    topic="$2"
    for i in $(seq 1 6)
    do
        if ! produce_as "$user" "$topic" > "$TMP_DIR/produce.log" 2>&1
        then
            if grep -q "TopicAuthorizationException" "$TMP_DIR/produce.log"
            then
                log "✅ User:$user is not authorized to write to $topic (TopicAuthorizationException)"
                return 0
            fi
        fi
        sleep 5
    done
    cat "$TMP_DIR/produce.log"
    logerror "❌ User:$user should get TopicAuthorizationException on $topic"
    exit 1
}

log "Step 1: register the Kafka cluster in the cluster registry of MDS with the name $CLUSTER_NAME"
playground rbac cluster-registry register --cluster-name "$CLUSTER_NAME"
kafka_id=$(playground rbac cluster-registry list --cluster-name "$CLUSTER_NAME" --json | jq -r '.[0].scope.clusters["kafka-cluster"] // empty')
if [ -z "$kafka_id" ]
then
    logerror "❌ $CLUSTER_NAME is not registered with the id of the Kafka cluster"
    exit 1
fi
log "✅ $CLUSTER_NAME is the Kafka cluster $kafka_id"

log "Step 2: two LDAP users without any role binding, and a topic"
playground rbac user add --user registryApp --password registryApp
playground rbac user add --user registryOther --password registryOther
playground topic create --topic "$TOPIC"
expect_produce_denied registryApp "$TOPIC"

log "Step 3: a role binding that uses the cluster name instead of the cluster id: {\"clusterName\": \"$CLUSTER_NAME\"}"
playground rbac role-binding create --principal User:registryApp --role DeveloperWrite --resource "Topic:$TOPIC" --cluster-name "$CLUSTER_NAME"

log "The role binding listed with the scope of the cluster name"
playground rbac role-binding list --principal User:registryApp --cluster-name "$CLUSTER_NAME" | tee "$TMP_DIR/by-name.txt"
if ! grep -E "DeveloperWrite.*Topic:$TOPIC" "$TMP_DIR/by-name.txt" > /dev/null
then
    logerror "❌ the role binding DeveloperWrite on Topic:$TOPIC is not listed with --cluster-name $CLUSTER_NAME"
    exit 1
fi
log "The same role binding listed with the scope of the cluster id (the name is an alias of the id)"
playground rbac role-binding list --principal User:registryApp --scope kafka | tee "$TMP_DIR/by-id.txt"
if ! grep -E "DeveloperWrite.*Topic:$TOPIC" "$TMP_DIR/by-id.txt" > /dev/null
then
    logerror "❌ the role binding created with --cluster-name $CLUSTER_NAME is not listed with the cluster id $kafka_id"
    exit 1
fi
log "✅ the role binding is the same with the cluster name and with the cluster id"

log "Step 4: User:registryApp got DeveloperWrite through the cluster name, User:registryOther got nothing"
expect_produce_allowed registryApp "$TOPIC"
expect_produce_denied registryOther "$TOPIC"

log "Step 5: unregister the cluster"
playground rbac cluster-registry unregister --cluster-name "$CLUSTER_NAME"
if playground rbac cluster-registry list --cluster-name "$CLUSTER_NAME" > /dev/null 2>&1
then
    logerror "❌ $CLUSTER_NAME is still in the cluster registry"
    exit 1
fi
log "✅ $CLUSTER_NAME is not in the cluster registry anymore"
playground rbac cluster-registry list
log "The role bindings of User:registryApp after unregistering the name (this command does not delete role bindings)"
playground rbac role-binding list --principal User:registryApp --scope kafka

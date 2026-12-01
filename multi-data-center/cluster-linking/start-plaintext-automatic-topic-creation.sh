#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "6.9.9"; then
    logwarn "Cluster Linking is GA since CP 7.0 only"
    exit 111
fi

playground start-environment --environment mdc-plaintext --docker-compose-override-file "${PWD}/docker-compose.mdc-plaintext.yml"

log "Create topic demo"
playground topic create --cluster us --topic demo --nb-partitions 1

log "Sending 20 messages in US cluster"
playground topic produce --cluster us --topic demo --nb-messages 20 --value "us_sale_%g ${RANDOM}"

log "Verify we have received the data in source cluster using consumer group id my-consumer-group, we read only 5 messages"
docker container exec -i connect-us bash -c "kafka-console-consumer --bootstrap-server broker-us:9092 --topic demo --from-beginning --max-messages 5 --consumer-property group.id=my-consumer-group"

log "Create the cluster link on the destination cluster (with metadata.max.age.ms=5 seconds + consumer.offset.sync.enable=true + consumer.offset.sync.ms=3000 + consumer.offset.sync.json set to all consumer groups + auto.create.mirror.topics.enable=true + automatic-topic-creation-filters.json  set to all the topics prefixed by 'demo' )"
playground cluster-link create --cluster europe --link demo-link \
    --config bootstrap.servers=broker-us:9092 \
    --config metadata.max.age.ms=5000 \
    --config consumer.offset.sync.enable=true \
    --config consumer.offset.sync.ms=3000 \
    --config auto.create.mirror.topics.enable=true \
    --consumer-group-filters-json-file "${DIR}/consumer.offset.sync.json" \
    --topic-filters-json-file "${DIR}/automatic-topic-creation-filters.json"
playground cluster-link list --cluster europe --link demo-link --wait-for-state ACTIVE

log "Wait for the mirror topic demo to be automatically created, and check its state and lag"
playground cluster-link mirror describe --cluster europe --topic demo --wait-for-state ACTIVE

log "Wait 6 seconds for consumer.offset sync to happen (2 times consumer.offset.sync.ms=3000)"
sleep 6

log "Verify that current offset is consistent in source and destination"
log "Describe consumer group my-consumer-group at Source cluster"
playground consumer-group describe --cluster us --group my-consumer-group

log "Describe consumer group my-consumer-group at Destination cluster"
playground consumer-group describe --cluster europe --group my-consumer-group

log "Consume from the mirror topic on the destination cluster and verify consumer offset is working, it should start at 6"
docker container exec -i connect-us bash -c "kafka-console-consumer --bootstrap-server broker-europe:9092 --topic demo --max-messages 5 --consumer-property group.id=my-consumer-group"

log "Describe consumer group my-consumer-group at Destination cluster."
playground consumer-group describe --cluster europe --group my-consumer-group
log "sleep 6 seconds"
sleep 6
log "Describe consumer group my-consumer-group at Destination cluster. Note: the current-offset has been overwritten due to the consumer offset sync"
playground consumer-group describe --cluster europe --group my-consumer-group

log "Stop consumer offset sync for consumer group my-consumer-group"
playground cluster-link config set --cluster europe --link demo-link --config-file "${DIR}/new-consumer-offset-group-filters.properties"

sleep 6

log "Consume from the source cluster another 10 messages, up to 15"
docker container exec -i connect-us bash -c "kafka-console-consumer --bootstrap-server broker-us:9092 --topic demo --max-messages 10 --consumer-property group.id=my-consumer-group"

log "Consume from the destination cluster, it will continue from it's last offset 10"
docker container exec -i connect-us bash -c "kafka-console-consumer --bootstrap-server broker-europe:9092 --topic demo --max-messages 5 --consumer-property group.id=my-consumer-group"

log "Verify that the topic mirror is read-only: producing to it fails"
set +e
playground topic produce --cluster europe --topic demo --nb-messages 1 --value "europe_sale_%g ${RANDOM}" \
    --producer-property delivery.timeout.ms=15000 --producer-property request.timeout.ms=10000
rc=$?
set -e
if [ $rc -eq 0 ]
then
    logerror "❌ producing to mirror topic demo on europe should fail"
    exit 1
fi
log "✅ producing to mirror topic demo on europe failed, as expected"

log "Modify the source topic config, set retention.ms"
playground topic alter --cluster us --topic demo --add-config retention.ms=123456890

log "Check the Source Topic Configuration"
playground topic describe --cluster us --topic demo

log "Wait 6 seconds (default is 5 minutes metadata.max.age.ms, but we modified it to 5 seconds)"
sleep 6

log "Check the Destination Topic Configuration"
playground topic describe --cluster europe --topic demo

log "Alter the number of partitions on the source topic"
playground topic add-partitions --cluster us --topic demo --nb-partitions 8

log "Verify the change on the source topic"
playground topic describe --cluster us --topic demo

log "Wait 6 seconds (default is 5 minutes metadata.max.age.ms, but we modified it to 5 seconds)"
sleep 6

log "Verify the change on the destination topic"
playground topic describe --cluster europe --topic demo

log "List mirror topics"
playground cluster-link list --cluster europe --link demo-link --include-topics

log "Cut over the mirror topic to make it writable"
playground cluster-link mirror promote --cluster europe --topic demo

log "Produce to both topics to verify divergence"

log "Sending data again in US cluster"
playground topic produce --cluster us --topic demo --nb-messages 10 --value "us_sale_%g ${RANDOM}"

log "Sending data in EUROPE cluster"
playground topic produce --cluster europe --topic demo --nb-messages 10 --value "europe_sale_%g ${RANDOM}"

set +e
log "Delete the cluster link"
playground cluster-link delete --cluster europe --link demo-link

exit 0
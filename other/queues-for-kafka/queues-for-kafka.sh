#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "8.1.99"
then
    logwarn "Queues for Kafka (share groups, KIP-932) need CP 8.2 or later"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example sets the share coordinator of the single broker of the plaintext environment"
    exit 111
fi

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

TMP_DIR=$(mktemp -d)
trap 'rm -rf "$TMP_DIR"' EXIT

# number of records processed by a share consumer, from the summary line it prints when it exits
function nb_processed () {
    nb=$(grep -o "Processed a total of [0-9]* messages" "$1" | awk '{print $5}' | tail -1)
    echo "${nb:-0}"
}

# share groups are enabled by default from CP 8.4, CP 8.2 and 8.3 need share.version=1.
# share.version=2 is needed for dead-letter queues (KIP-1191, CP 8.4)
if version_gt $TAG_BASE "8.3.99"
then
    DLQ_SUPPORTED=1
    playground share-group enable --dlq
else
    DLQ_SUPPORTED=0
    playground share-group enable
fi

log "Step 1: 3 share consumers read the same partition"
playground topic create --topic orders --nb-partitions 1

log "A share group starts at the latest offset by default: read the records already in the topic"
playground share-group config set --group orders-workers --config share.auto.offset.reset=earliest

for i in 1 2 3
do
    # share.acquire.mode=record_limit makes max.poll.records strict: one record per poll, so the consumers share the work
    playground share-group consume --topic orders --group orders-workers \
        --consumer-property share.acquire.mode=record_limit \
        --consumer-property max.poll.records=1 \
        --timeout 30 > "$TMP_DIR/orders-consumer-$i.log" 2>&1 &
done

playground share-group describe --group orders-workers --wait-for-members 3

log "Produce 30 records to topic orders (1 partition)"
playground topic produce -t orders --nb-messages 30 --value "order-%g"

log "Waiting for the 3 share consumers to exit (30 seconds without record)"
wait

total=0
nb_consumers_with_records=0
for i in 1 2 3
do
    nb=$(nb_processed "$TMP_DIR/orders-consumer-$i.log")
    log "share consumer $i processed $nb records"
    grep "order-" "$TMP_DIR/orders-consumer-$i.log" | head -5 || true
    total=$(( total+nb ))
    if [ "$nb" -gt 0 ]
    then
        nb_consumers_with_records=$(( nb_consumers_with_records+1 ))
    fi
done

if [ $total -ne 30 ]
then
    logerror "❌ the 3 share consumers processed $total records, expected 30 (each record exactly once)"
    exit 1
fi
log "✅ the 30 records were processed once, by $nb_consumers_with_records share consumers, from a single partition"
if [ $nb_consumers_with_records -lt 2 ]
then
    if version_gt $TAG_BASE "8.3.99"
    then
        logerror "❌ only one share consumer got records: with a consumer group, that is expected on 1 partition, not with a share group"
        exit 1
    fi
    logwarn "only one share consumer got records (share.acquire.mode=record_limit may not exist in CP $TAG_BASE)"
fi

log "Step 2: the share group after the records were acknowledged: lag 0"
playground share-group list
playground share-group describe --group orders-workers

log "Step 3: records released by the consumer are delivered again, up to share.delivery.count.limit"
playground topic create --topic payments --nb-partitions 1

group_configs=(--config share.auto.offset.reset=earliest --config share.delivery.count.limit=3)
if [ $DLQ_SUPPORTED -eq 1 ]
then
    log "Create the dead-letter queue topic dlq.payments (the name must start with dlq., errors.deadletterqueue.group.enable=true)"
    playground topic create --topic dlq.payments --nb-partitions 1 --config errors.deadletterqueue.group.enable=true
    group_configs+=(--config errors.deadletterqueue.topic.name=dlq.payments --config errors.deadletterqueue.copy.record.enable=true)
fi
playground share-group config set --group payments-workers "${group_configs[@]}"

playground topic produce -t payments --nb-messages 5 --value "payment-%g"

log "A share consumer that releases every record it gets (--release), like an application that fails to process them"
playground share-group consume --topic payments --group payments-workers --release --timeout 15 > "$TMP_DIR/payments-consumer.log" 2>&1
cat "$TMP_DIR/payments-consumer.log"
nb=$(nb_processed "$TMP_DIR/payments-consumer.log")
if [ "$nb" -ne 15 ]
then
    logerror "❌ the share consumer got $nb deliveries, expected 15 (5 records x share.delivery.count.limit=3)"
    exit 1
fi
log "✅ each of the 5 records was delivered 3 times (Delivery:1, 2, 3), then the broker stopped delivering it"

if [ $DLQ_SUPPORTED -eq 1 ]
then
    log "Step 4: the 5 records that exhausted their delivery count are in the dead-letter queue dlq.payments, with __dlq.errors.* headers"
    playground topic consume --topic dlq.payments --min-expected-messages 5 --timeout 60
else
    logwarn "Step 4 skipped: dead-letter queues for share groups (KIP-1191) need CP 8.4 or later, the 5 records were archived"
fi

playground share-group describe --group payments-workers

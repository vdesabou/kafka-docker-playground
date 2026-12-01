#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "5.3.99"; then
    logwarn "Tiered Storage is available since CP 5.4 only"
    exit 111
fi

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
if [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ]
then
    logwarn "this example sets Tiered Storage on the broker of the plaintext environment"
    exit 111
fi

playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# credentials of MinIO, for playground storage (the broker gets them from docker-compose.plaintext.yml)
export AWS_ACCESS_KEY_ID=AKIAIOSFODNN7EXAMPLE
export AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI7K7MDENG8bPxRfiCYEXAMPLEKEY
BUCKET_URL="s3://tiered-storage/tiered-storage-$TAG"

log "Create topic tiered: Tiered Storage enabled, 1 MB segments, segments kept 10 seconds on the broker disk once tiered"
playground topic create --topic tiered --nb-partitions 1 \
    --config confluent.tier.enable=true \
    --config confluent.tier.local.hotset.ms=10000 \
    --config segment.bytes=1048576

log "Sending 20000 records of 1 KB (about 20 segments of 1 MB)"
playground topic produce --topic tiered --nb-messages 20000 --record-size 1000 --forced-value '{"order": %g}'

# ⚠️ playground topic get-size (kafka-log-dirs) does not go down when the segments leave the broker disk: on Confluent
# Server the size it reports includes the tiered part
playground topic get-size --topic tiered

log "Step 1: the closed segments are uploaded to the bucket in MinIO"
if ! playground storage wait-for-objects --url "$BUCKET_URL" --endpoint http://minio:9000 --include "segment" --min-expected-objects 10 --max-wait 180
then
    # the broker logs the failed uploads at INFO level, as retries of the archive task: show why
    logerror "❌ no segment in the bucket, last upload errors of the broker:"
    playground container logs -c broker --no-follow --grep "Exception" 2>/dev/null | grep -E "TierObjectStore|AmazonS3Exception|SdkClientException|Caused by" | tail -6 | cut -c 1-600
    playground storage ls --url "s3://tiered-storage" --endpoint http://minio:9000 --max-objects 10 || true
    exit 1
fi
playground storage ls --url "$BUCKET_URL" --endpoint http://minio:9000 --max-objects 10

log "Step 2: once tiered and older than confluent.tier.local.hotset.ms, the segments are deleted from the broker disk"
if ! playground container logs -c broker --wait-for-log "Deleted log /var/lib/kafka/data/tiered-0/" --max-wait 240
then
    logerror "❌ no segment of tiered was deleted from the broker disk after 240 seconds"
    playground topic describe --topic tiered
    log "broker log lines about the hotset, the retention and the deletion of segments of tiered:"
    playground container logs -c broker --no-follow --tail all 2>/dev/null | grep -iE "hotset|retention|delet|tiered-0" | grep -v "^\s*at " | tail -30 | cut -c 1-400
    exit 1
fi
log "✅ the tiered segments were deleted from the broker disk (only the hotset and the active segment stay)"
playground topic get-size --topic tiered

log "Step 3: the 20000 records are still consumable from the beginning: the broker reads the old ones back from MinIO"
playground topic consume --topic tiered --min-expected-messages 20000 --timeout 180 --max-messages 5

# the old segments only exist in the bucket now (step 2): consuming the 20000 records from the beginning means the broker
# fetched them back from MinIO
log "✅ the 20000 records were consumed from the beginning while their old segments only exist in MinIO: the broker read them back from Tiered Storage"
log "Tier fetcher metrics of the broker (display only)"
playground get-jmx-metrics -c broker --mbean "kafka.tier.fetcher:*" 2>/dev/null | grep -iE "bytes|fetch" | head -10 || true

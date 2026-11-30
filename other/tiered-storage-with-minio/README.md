# Tiered Storage with MinIO

## Objective

Quickly test [Tiered Storage](https://docs.confluent.io/platform/current/clusters/tiered-storage.html) of Confluent Server with [MinIO](https://min.io/), an S3 compatible object store that runs in a container: no cloud account or credentials needed, so it runs in CI. For Amazon S3, see [tiered-storage-with-aws](../tiered-storage-with-aws/).

## How to run

```bash
playground run -f tiered-storage-with-minio<tab>
```

## Broker configuration

`docker-compose.plaintext.yml` adds MinIO, creates the bucket `tiered-storage` (`mc mb`), and sets on the broker the configuration of the documentation for MinIO:

```properties
confluent.tier.feature=true
confluent.tier.enable=true
confluent.tier.backend=S3
confluent.tier.s3.bucket=tiered-storage
confluent.tier.s3.prefix=tiered-storage-<CP version>
confluent.tier.s3.region=us-east-1
confluent.tier.s3.aws.endpoint.override=http://minio:9000
# required for CP 7.9.1 or later when an endpoint override is used
confluent.tier.s3.ipv6.enabled=false
confluent.tier.s3.force.path.style.access=true
confluent.tier.metadata.replication.factor=1
# the hotset is checked every 10 seconds (instead of 5 minutes)
log.retention.check.interval.ms=10000
```

The MinIO credentials are passed to the broker as the environment variables `AWS_ACCESS_KEY_ID` and `AWS_SECRET_ACCESS_KEY` (used when `broker.properties` has no credentials).

`confluent.tier.s3.sse.algorithm=none` is required with MinIO: Confluent Server asks for server-side encryption (`AES256`) by default, and a MinIO without KMS refuses every upload. The broker only logs it at INFO level, as retries of the archive task:

```text
Caused by: com.amazonaws.services.s3.model.AmazonS3Exception: Server side encryption specified but KMS is not configured (KMS not configured for a server side encrypted objects) (Service: Amazon S3; Status Code: 501; Error Code: NotImplemented; ...)
```

## What the script does

1. creates topic `tiered` with `confluent.tier.enable=true`, `confluent.tier.local.hotset.ms=10000` and 1 MB segments (`segment.bytes=1048576`), and produces 20000 records of 1 KB (about 20 segments)
2. waits for the closed segments in the bucket: `playground storage wait-for-objects --url s3://tiered-storage/tiered-storage-<CP version> --endpoint http://minio:9000 --include segment`, then lists them with `playground storage ls`
3. waits until the segments are deleted from the broker disk (tiered, and older than the hotset), with `playground container logs -c broker --wait-for-log "Deleted log /var/lib/kafka/data/tiered-0/"`:

   ```text
   INFO Deleted log /var/lib/kafka/data/tiered-0/00000000000000018720.log.deleted. (org.apache.kafka.storage.internals.log.LogSegment)
   ```

   ⚠️ `playground topic get-size` (`kafka-log-dirs`) can't show it: on Confluent Server the size it reports includes the tiered part, it stayed at 19.1 MB after the local segments were deleted
4. consumes the 20000 records from the beginning: their old segments only exist in MinIO after step 3, so the broker reads them back from Tiered Storage

## Use it in a repro

```bash
# objects in the bucket
playground storage ls --url s3://tiered-storage --endpoint http://minio:9000

# segments deleted from the broker disk once tiered (kafka-log-dirs / topic get-size includes the tiered part)
playground container logs -c broker --no-follow --grep "Deleted log /var/lib/kafka/data/<topic>-"

# archiver and fetcher metrics
playground get-jmx-metrics -c broker --mbean "kafka.tier.tasks.archive:type=TierArchiver,*"
playground get-jmx-metrics -c broker --mbean "kafka.tier.fetcher:*"
```

Note: `playground storage` needs the MinIO credentials in `AWS_ACCESS_KEY_ID` / `AWS_SECRET_ACCESS_KEY` (`AKIAIOSFODNN7EXAMPLE` / `wJalrXUtnFEMI7K7MDENG8bPxRfiCYEXAMPLEKEY`): the script exports them.

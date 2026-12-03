#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if ! version_gt $TAG_BASE "5.9.99" && version_gt $CONNECTOR_TAG "1.9.9"
then
    logwarn "connector version >= 2.0.0 do not support CP versions < 6.0.0"
    exit 111
fi

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.6.15"
then
     logwarn "minimal supported connector version is 2.6.16 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

# Azurite, the Azure Storage emulator: no Azure account, no az login. devstoreaccount1 and its key are the public
# development account of Azurite (documented by Microsoft), not a secret
PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
# like minio-sink.sh: on CFK the azurite command is not split into arguments, and playground storage (rclone in a docker
# container) cannot reach a store that runs in the cluster
if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     logwarn "this test is not supported with cfk"
     exit 111
fi
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.azurite.backup-and-restore.yml"

log "Creating Azure Blob Storage Sink connector, writing to Azurite (store.url)"
playground connector create-or-update --connector azure-blob-sink << EOF
{
    "connector.class": "io.confluent.connect.azure.blob.AzureBlobStorageSinkConnector",
    "tasks.max": "1",
    "topics": "blob-topic",
    "flush.size": "3",
    "store.url": "http://azurite:10000/devstoreaccount1",
    "azblob.account.name": "devstoreaccount1",
    "azblob.account.key": "Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==",
    "azblob.container.name": "playground",
    "format.class": "io.confluent.connect.azure.blob.format.avro.AvroFormat",
    "confluent.license": "",
    "confluent.topic.bootstrap.servers": "broker:9092",
    "confluent.topic.replication.factor": "1",
    "errors.tolerance": "all",
    "errors.log.enable": "true",
    "errors.log.include.messages": "true"
}
EOF

log "Sending messages to topic blob-topic"
playground topic produce -t blob-topic --nb-messages 10 << 'EOF'
{
    "type": "record",
    "namespace": "com.github.vdesabou",
    "name": "Customer",
    "version": "1",
    "fields": [
        {
            "name": "count",
            "type": "long",
            "doc": "count"
        },
        {
            "name": "first_name",
            "type": "string",
            "doc": "First Name of Customer"
        },
        {
            "name": "last_name",
            "type": "string",
            "doc": "Last Name of Customer"
        },
        {
            "name": "address",
            "type": "string",
            "doc": "Address of Customer"
        }
    ]
}
EOF

log "Waiting for the 3 files of 3 records (flush.size=3) in the container"
playground storage wait-for-objects --connector azure-blob-sink --topic blob-topic --min-expected-objects 3 --max-wait 120

log "Listing the objects of the container"
playground storage ls --connector azure-blob-sink --topic blob-topic

log "Creating Azure Blob Storage Source connector, reading the files of the sink back from Azurite"
playground connector create-or-update --connector azure-blob-source << EOF
{
    "connector.class": "io.confluent.connect.azure.blob.storage.AzureBlobStorageSourceConnector",
    "tasks.max": "1",
    "store.url": "http://azurite:10000/devstoreaccount1",
    "azblob.account.name": "devstoreaccount1",
    "azblob.account.key": "Eby8vdM02xNOcqFlqUwJPLlmEtlCDXJ1OUzFT50uSRZ6IFsuFq2UVErCz4I6tq/K1SZFPTOtr/KBHBeksoGMGw==",
    "azblob.container.name": "playground",
    "format.class": "io.confluent.connect.cloud.storage.source.format.CloudStorageAvroFormat",
    "confluent.license": "",
    "confluent.topic.bootstrap.servers": "broker:9092",
    "confluent.topic.replication.factor": "1",
    "transforms" : "AddPrefix",
    "transforms.AddPrefix.type" : "org.apache.kafka.connect.transforms.RegexRouter",
    "transforms.AddPrefix.regex" : ".*",
    "transforms.AddPrefix.replacement" : "copy_of_\$0"
}
EOF

log "Verifying topic copy_of_blob-topic: the 9 records of the 3 files"
playground topic consume --topic copy_of_blob-topic --min-expected-messages 9 --timeout 60

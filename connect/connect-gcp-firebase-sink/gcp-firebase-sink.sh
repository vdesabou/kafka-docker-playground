#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "1.2.6"
then
     logwarn "minimal supported connector version is 1.2.7 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

GCP_FIREBASE_REGION=${GCP_FIREBASE_REGION:-europe-west1}
if [ "$GCP_FIREBASE_REGION" == "us-central1" ]
then
     GCP_FIREBASE_DATABASE_REFERENCE="https://${GCP_PROJECT}.firebaseio.com/musicBlog"
else
     GCP_FIREBASE_DATABASE_REFERENCE="https://${GCP_PROJECT}-default-rtdb.${GCP_FIREBASE_REGION}.firebasedatabase.app/musicBlog"
fi

# the connector loads a service_account JSON key only: ADC is refused (see the GCP page of the docs)
GCP_CONNECTOR_NEEDS_SERVICE_ACCOUNT_KEY=true
handle_gcp_credentials

# the example uses the service account key (admin access, bypasses the security rules): the database never needs open rules
if [ "$(curl -s -m 15 -o /dev/null -w '%{http_code}' "${GCP_FIREBASE_DATABASE_REFERENCE%/musicBlog}/.json?shallow=true" || true)" == "200" ]
then
     logwarn "the Realtime Database is readable without authentication: set its rules to {\".read\": false, \".write\": false} (Firebase console > Realtime Database > Rules), the example doesn't need open rules"
fi

log "Removing all data"
docker run -v ${DIR}/keyfile.json:/tmp/keyfile.json -e GOOGLE_APPLICATION_CREDENTIALS="/tmp/keyfile.json" -e PROJECT=$GCP_PROJECT -i andreysenov/firebase-tools firebase database:remove / --project "$GCP_PROJECT" --force

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

log "Creating GCP Firebase Sink connector"
playground connector create-or-update --connector firebase-sink  << EOF
{
  "connector.class" : "io.confluent.connect.firebase.FirebaseSinkConnector",
  "tasks.max" : "1",
  "topics":"artists,songs",
  "gcp.firebase.credentials.path": "/tmp/keyfile.json",
  "gcp.firebase.database.reference": "${GCP_FIREBASE_DATABASE_REFERENCE}",
  "insert.mode":"update",
  "key.converter": "org.apache.kafka.connect.storage.StringConverter",
  "value.converter" : "io.confluent.connect.avro.AvroConverter",
  "value.converter.schema.registry.url":"http://schema-registry:8081",
  "confluent.topic.bootstrap.servers": "broker:9092",
  "confluent.topic.replication.factor": "1"
}
EOF


playground topic produce -t artists --nb-messages 4 --key "artistId%g" << 'EOF'
{
  "fields": [
    {
      "name": "name",
      "type": "string"
    },
    {
      "name": "genre",
      "type": "string"
    }
  ],
  "name": "artists",
  "type": "record"
}
EOF

log "Produce Avro data to topic songs"
playground topic produce -t songs --nb-messages 3 --key "songId%g" << 'EOF'
{
  "fields": [
    {
      "name": "title",
      "type": "string"
    },
    {
      "name": "artist",
      "type": "string"
    }
  ],
  "name": "songs",
  "type": "record"
}
EOF

log "Verifying data is in Firebase"
docker run -v ${DIR}/keyfile.json:/tmp/keyfile.json -e GOOGLE_APPLICATION_CREDENTIALS="/tmp/keyfile.json" -e PROJECT=$GCP_PROJECT -i andreysenov/firebase-tools firebase database:get / --project "$GCP_PROJECT" | jq . > /tmp/result.log  2>&1
cat /tmp/result.log
grep "artist" /tmp/result.log

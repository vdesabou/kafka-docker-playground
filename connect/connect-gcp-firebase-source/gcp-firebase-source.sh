#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "1.2.6"
then
     logwarn "minimal supported connector version is 1.2.7 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/current/connect/supported-connector-version-8.1.html#supported-connector-versions-in-cp-8-1"
     exit 111
fi

# the connector loads a service_account JSON key only: ADC is refused (see the GCP page of the docs)
GCP_CONNECTOR_NEEDS_SERVICE_ACCOUNT_KEY=true
handle_gcp_credentials

GCP_FIREBASE_REGION=${GCP_FIREBASE_REGION:-europe-west1}
if [ "$GCP_FIREBASE_REGION" == "us-central1" ]
then
     GCP_FIREBASE_DATABASE_REFERENCE="https://${GCP_PROJECT}.firebaseio.com/musicBlog"
else
     GCP_FIREBASE_DATABASE_REFERENCE="https://${GCP_PROJECT}-default-rtdb.${GCP_FIREBASE_REGION}.firebasedatabase.app/musicBlog"
fi

# the example uses the service account key (admin access, bypasses the security rules): the database never needs open rules
if [ "$(curl -s -m 15 -o /dev/null -w '%{http_code}' "${GCP_FIREBASE_DATABASE_REFERENCE%/musicBlog}/.json?shallow=true" || true)" == "200" ]
then
     logwarn "the Realtime Database is readable without authentication: set its rules to {\".read\": false, \".write\": false} (Firebase console > Realtime Database > Rules), the example doesn't need open rules"
fi

log "Removing all data"
docker run -p 9005:9005 -v ${DIR}/keyfile.json:/tmp/keyfile.json -e GOOGLE_APPLICATION_CREDENTIALS="/tmp/keyfile.json" -e PROJECT=$GCP_PROJECT -i andreysenov/firebase-tools firebase database:remove / --project "$GCP_PROJECT" --force
log "Adding data from musicBlog.json"
docker run -p 9005:9005 -v ${DIR}/keyfile.json:/tmp/keyfile.json -e GOOGLE_APPLICATION_CREDENTIALS="/tmp/keyfile.json" -v $PWD/../../connect/connect-gcp-firebase-source/musicBlog.json:/tmp/musicBlog.json -e PROJECT=$GCP_PROJECT -i andreysenov/firebase-tools firebase database:set / /tmp/musicBlog.json --project "$GCP_PROJECT" --force
log "Verifying data is in Firebase"
docker run -p 9005:9005 -v ${DIR}/keyfile.json:/tmp/keyfile.json -e GOOGLE_APPLICATION_CREDENTIALS="/tmp/keyfile.json" -e PROJECT=$GCP_PROJECT -i andreysenov/firebase-tools firebase database:get / --project "$GCP_PROJECT" | jq .

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

log "Creating GCP Firebase Source connector"
playground connector create-or-update --connector firebase-source  << EOF
{
    "connector.class" : "io.confluent.connect.firebase.FirebaseSourceConnector",
    "tasks.max" : "1",
    "gcp.firebase.credentials.path": "/tmp/keyfile.json",
    "gcp.firebase.database.reference": "${GCP_FIREBASE_DATABASE_REFERENCE}",
    "gcp.firebase.snapshot":"true",
    "confluent.topic.bootstrap.servers": "broker:9092",
    "confluent.topic.replication.factor": "1",
    "errors.tolerance": "all",
    "errors.log.enable": "true",
    "errors.log.include.messages": "true"
}
EOF

sleep 10

log "Verify messages are in topic artists"
playground topic consume --topic artists --min-expected-messages 3 --timeout 60

log "Verify messages are in topic songs"
playground topic consume --topic songs --min-expected-messages 3 --timeout 60

# Fully Managed GCP Firestore Sink connector

## Objective

Quickly test the [Fully Managed GCP Firestore Sink](https://docs.confluent.io/cloud/current/connectors/cc-gcp-firestore-sink.html) connector.

The connector writes to a Firestore database (enterprise edition) through its MongoDB compatible endpoint.

## Prerequisites

> `playground account gcp setup` configures the GCP project (APIs, service account with its roles, key stored as `GCP_KEYFILE_CONTENT`: no `keyfile.json` to copy here), see [GCP examples: set up a project](https://kafka-docker-playground.io/#/gcp). `playground account gcp check` verifies it.

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

You need an active Google Cloud Platform (GCP) account with authorization to create resources.

| Variable | Description |
| --- | --- |
| `GCP_PROJECT` | GCP project id (required) |
| `GCP_KEYFILE_CONTENT` | Optional: service account key content (or `keyfile.json` in this folder). Without it, the example uses your gcloud login (`gcloud auth application-default login`) |
| `GCP_FIRESTORE_USER_CREDS` | Optional: name of the Firestore user credential to create (default `pg<user>fmfirestore`) |
| `GCP_FIRESTORE_CONNECTION_PASSWORD` | Optional: use this password instead of creating/rotating the Firestore user credential |
| `GCP_FIRESTORE_IAM_PROPAGATION_WAIT_SECONDS` | Optional: wait after granting the IAM role (default `60`) |
| `GCP_FIRESTORE_USER_CREDS_MAX_ATTEMPTS` | Optional: attempts to create the Firestore user credential, 15 seconds apart (default `6`): Firestore can answer `ABORTED` right after the database is created |

GCP credentials: no service account key is needed. The connector logs in to Firestore with a Firestore user credential
(username / password) that the example creates, and the `gcloud` commands of the example use a short-lived access token
from your gcloud login:

```bash
gcloud auth application-default login
playground secrets set GCP_PROJECT --value <project id> --plain
playground account gcp check
```

A service account key (`GCP_KEYFILE_CONTENT`, or `keyfile.json` in this folder) is still used when you have one.

Permissions of your account (or of the service account):

* add the permissions listed [here](https://docs.cloud.google.com/firestore/mongodb-compatibility/docs/create-databases#permissions)
* add the `Project IAM Admin` role, needed to grant `roles/datastore.user` to the Firestore user

## How to run

```bash
playground run -f fully-managed-gcp-firestore-sink.sh
```

The GCP region defaults to `europe-west2`, override it with `GCP_FIRESTORE_REGION`.

| Script | Description |
| --- | --- |
| `fully-managed-gcp-firestore-sink.sh` | Sinks Avro records to a Firestore collection |

## What the script does

1. Bootstraps the Confluent Cloud environment on GCP and recreates topic `products`.
2. Creates a Firestore database (enterprise edition, MongoDB compatible), retrieves its MongoDB endpoint, creates (or rotates) a Firestore user credential and grants it `roles/datastore.user`.
3. Produces 3 Avro records to `products`.
4. Creates the `FirestoreSink` fully managed connector writing to collection `kafka_products`.
5. Queries the collection with `mongosh` and checks that the `notebooks` record is present.
6. Asks before deleting the connector; on exit, revokes the IAM role and deletes the user credential and the database.

# GCP Dataproc Sink connector

> [!WARNING]
> **Not working**: the connector must be deployed on a VM in the same GCP subnet as the Dataproc cluster, so it cannot work with the playground. The script exits immediately with an error.

## Objective

Quickly test the [GCP Dataproc Sink](https://docs.confluent.io/current/connect/kafka-connect-gcp-dataproc/sink/index.html#quick-start) connector.

## Prerequisites

> `playground account gcp setup` configures the GCP project (APIs, service account with its roles, key stored as `GCP_KEYFILE_CONTENT`: no `keyfile.json` to copy here), see [GCP examples: set up a project](https://kafka-docker-playground.io/#/gcp). `playground account gcp check` verifies it.
>
> 🔑 This connector loads a service account key only: an ADC file (`gcloud auth application-default login`) is refused, so without `GCP_KEYFILE_CONTENT` or a `keyfile.json` the example stops before starting anything.

An active Google Cloud Platform (GCP) account with authorization to create resources.

| Variable | Description |
| --- | --- |
| `GCP_PROJECT` | GCP project ID |
| `GCP_KEYFILE_CONTENT` | Content of the service account key file (only if `keyfile.json` is not present) |

### GCP Dataproc setup

* Make sure to enable the API in your Dataproc console:

![Dataproc API](Screenshot5.png)

* Create a `Service Account` from the IAM & Admin console.

Set `Service account name`:

![Service Account setup](Screenshot1.png)

Choose permission `Dataproc`->`Dataproc Administrator` and the role `Storage`->`Storage Object Viewer`:

![Service Account setup](Screenshot2.png)

Create Key:

![Service Account setup](Screenshot3.png)

Download it as JSON:

![Service Account setup](Screenshot4.png)

Rename it to `keyfile.json` and place it in the example folder, or set the environment variable `GCP_KEYFILE_CONTENT` with its content, generated with:

```bash
export GCP_KEYFILE_CONTENT=$(cat keyfile.json | jq -aRs . | sed 's/^"//' | sed 's/"$//')
```

## How to run

```bash
playground run -f gcp-dataproc-sink.sh
```

| Script | Description |
| --- | --- |
| `gcp-dataproc-sink.sh` | Sink Avro records to a Dataproc cluster (currently exits with an error, see above) |

## What the script would do

1. Authenticates with the service account and creates Dataproc cluster `playground-cluster` in `us-east1`.
2. Produces 10 Avro records to topic `test_dataproc` with `playground topic produce`.
3. Creates the `gcp-dataproc-sink` connector (`flush.size=3`).
4. Deletes the Dataproc cluster.

When run from outside the cluster subnet, the task fails with `java.net.UnknownHostException: playground-cluster-m`.

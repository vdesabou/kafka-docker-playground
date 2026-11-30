# Fully Managed Marketo Sink connector

## Objective

Quickly test the [Fully Managed Marketo Sink](https://docs.confluent.io/cloud/current/connectors/cc-marketo-sink.html) connector.

## Prerequisites

> `playground account marketo setup` validates and stores the values below, `playground account marketo check` tells you in a few seconds whether they still work (expired, paused, idle…), see [Accounts of the examples](https://kafka-docker-playground.io/#/accounts?id=🧾-the-saas-accounts).

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

See [Marketo setup](#marketo-setup) below to get these values: an API-only user and a custom LaunchPoint service.

| Variable | Description |
| --- | --- |
| `MARKETO_ENDPOINT_URL` | Marketo REST endpoint, e.g. `https://<munchkin-id>.mktorest.com` (the Munchkin ID is extracted from it) |
| `MARKETO_CLIENT_ID` | LaunchPoint service client id |
| `MARKETO_CLIENT_SECRET` | LaunchPoint service client secret |

They can also be passed as positional arguments, in this order.

## How to run

```bash
export MARKETO_ENDPOINT_URL="https://<munchkin-id>.mktorest.com"
export MARKETO_CLIENT_ID="<client-id>"
export MARKETO_CLIENT_SECRET="<client-secret>"
playground run -f fully-managed-marketo-sink.sh
```

| Script | Description |
| --- | --- |
| `fully-managed-marketo-sink.sh` | Upserts 3 leads in Marketo (`marketo.operation` `upsert_lead`) |

## What the script does

1. Bootstraps the Confluent Cloud environment and recreates topic `marketo-leads`.
2. Produces 3 JSON records with operation `upsert_lead`, for example:

   ```json
   {"operation": "upsert_lead", "data": {"lookupField": "email", "email": "playground-...-1@example.com", "firstName": "John", "lastName": "Doe1"}}
   ```

3. Creates the `MarketoSink` fully managed connector with `marketo.operation` `upsert_lead`.
4. Verifies with the Marketo REST API that the 3 leads exist (up to 5 minutes).
5. Asks before deleting the connector; on exit, deletes the created leads.

## Marketo setup

Go to your [Marketo portal](https://engage-ab.marketo.com) (there is no trial or free version available).

### Create REST API Role

Click on `Admin` -> `Security` -> `Users & Roles` and create a new role which has all `Access API` selected (the sink connector needs read-write access to leads):

![Marketo setup](Screenshot1.png)

### Create REST API User

Click on `Admin` -> `Security` -> `Users & Roles`, create a new user and associate it with the REST API role that you created in the previous step.

### Create custom service

A custom service is required to uniquely identify your client application. To create a custom application, go to the `Admin` -> `LaunchPoint` screen and create a new service. Provide the Display Name, choose the "Custom" service type, provide a Description, and the user email address created in the previous step.

![Marketo setup](Screenshot2.png)

Once created, click on `View Details` to get the values for `MARKETO_CLIENT_ID` and `MARKETO_CLIENT_SECRET`.

### Getting endpoint URL

The REST API endpoint URL (`MARKETO_ENDPOINT_URL`) can be found in the `Admin` -> `Web Services` menu.

![Marketo setup](Screenshot3.png)

# Stream Sharing on Confluent Cloud

## Objective

Quickly test the provider side of [Stream Sharing](https://docs.confluent.io/cloud/current/stream-sharing/index.html):
"Confluent Stream Sharing exchanges data at the topic level between separate organizations". A topic and its schema
subject are shared by email with the `confluent stream-share provider` commands, then the share is described, listed,
its invitation resent, and the share revoked.

"You can only share data by inviting users through email": the consumer side (`confluent stream-share consumer redeem`)
needs the token of the invitation email ("To accept an invitation to shared data with the Confluent CLI, you need the
access token provided in the emailed invitation"), so it is not scripted; see [Redeem by hand](#redeem-by-hand).

## Prerequisites

See [Confluent Cloud examples](https://kafka-docker-playground.io/#/how-to-use?id=%f0%9f%8c%a4%ef%b8%8f-confluent-cloud-examples).

- Stream Sharing enabled for the organization (Administration > Organization settings > Stream Sharing), with a Stream
  Governance package for the environment (schema-enabled topics are shared with Confluent Cloud Schema Registry).
- The user logged in to the `confluent` CLI is `OrganizationAdmin` or `EnvironmentAdmin`.
- An email address you own: Confluent Cloud sends it a real invitation.

## How to run

```bash
playground run -f stream-sharing<tab>
```

| Environment variable | Description |
| --- | --- |
| `STREAM_SHARING_CONSUMER_EMAIL` | email address invited as consumer. Default: `CONFLUENT_CLOUD_EMAIL` (the user logged in to the `confluent` CLI in CI). Never use someone else's address |

## What the script does

1. `bootstrap_ccloud_environment`: environment and cluster (an existing one, or a new one).
2. Creates topic `stream_sharing_orders_<timestamp>` (one per run: an email can be invited only once to a topic) and
   sends 10 Avro orders, so subject `stream_sharing_orders_<timestamp>-value` exists.
3. Provider: `confluent stream-share provider invite create --email … --environment … --cluster … --topic …
   --schema-registry-subjects …` creates the share (`ss-xxx`) and sends the email.
4. Provider: `confluent stream-share provider share describe` (status `INVITED`, `consumer_name` is the invited email)
   and `share list` (the share is listed).
5. Provider: `confluent stream-share provider invite resend`.
6. Consumer: `confluent stream-share consumer share list` as the logged-in user ("You can view unredeemed shares from
   several organizations"); a warning only when the share is not there.
7. Provider: `confluent stream-share provider share delete --force` revokes the share, and the script checks it is gone or `DEACTIVATED`.
8. When it exits (success or failure), deletes the share, the topic and the subject.

## Redeem by hand

Comment out the `share delete` step, run the script, then from the organization of the consumer (the account of the
invited email, possibly a new organization: "Newly invited consumers can either log in to an existing Confluent Cloud
organization, or create a new account"):

```bash
confluent stream-share consumer redeem <token from the invitation email>
```

The response contains the bootstrap server, an API key and secret ("read-only access to your shared topics and
schemas") and the Schema Registry URL and credentials. A token is redeemable only once, and the invitation expires after
seven days. Revoke the share afterwards from the provider:

```bash
confluent stream-share provider share list
confluent stream-share provider share delete <ss-xxx> --force
```

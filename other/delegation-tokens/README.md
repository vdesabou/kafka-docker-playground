# Delegation tokens

## Objective

Quickly test [delegation tokens](https://docs.confluent.io/platform/current/security/authentication/delegation-tokens/overview.html): a lightweight shared secret between the brokers and a client, created by a SASL or SSL authenticated client, then given to other clients (workers of a framework, for example) so that they log in without a SCRAM credential, keytab or keystore of their own.

Delegation token authentication piggybacks on SASL/SCRAM: the client logs in with SCRAM, the token id as username, the HMAC as password, and `tokenauth="true"`:

```properties
sasl.jaas.config=org.apache.kafka.common.security.scram.ScramLoginModule required \
  username="<token id>" \
  password="<HMAC>" \
  tokenauth="true";
```

The example uses the [`playground broker delegation-token`](https://kafka-docker-playground.io/#/playground%20broker%20delegation-token) commands (`create`, `describe`, `renew`, `expire`, wrapping `kafka-delegation-tokens`), and the `--producer-property` / `--consumer-property` flags of `playground topic produce|consume` for the client of the token.

## Requirements

* it always starts the `sasl-scram` environment (the script exits with code 111, skipped, on cfk and ccloud), CP 8.0 or later: the override sets the secret on the KRaft `controller`, and before CP 8.0 the playground starts ZooKeeper (unless `ENABLE_KRAFT` is set)
* `delegation.token.secret.key` (the current name of the deprecated `delegation.token.master.key`), the same secret on the controller and on every broker: `docker-compose.sasl-scram.yml` sets `KAFKA_DELEGATION_TOKEN_SECRET_KEY`. With KRaft the tokens are stored in the metadata log, so the controller needs it too. Without it, creating a token fails with `DelegationTokenDisabledException: Delegation Token feature is not enabled.`

## How to run

```bash
playground run -f delegation-tokens<tab>
```

## What the script does

1. creates a token as user `client` (the SCRAM user of the CLI in the `sasl-scram` environment) with `playground broker delegation-token create --json`, and describes it with `--owner-principal User:client` (without an owner, `kafka-delegation-tokens --describe` asks for the tokens of the "current user" and answered `Total number of tokens : 0` here): its expiry date is `delegation.token.expiry.time.ms` of the brokers (24 hours by default), its max date `delegation.token.max.lifetime.ms` (7 days)
2. produces 10 records to topic `orders` and consumes them back with the token: `--producer-property` / `--consumer-property` `sasl.jaas.config=... username="<token id>" password="<HMAC>" tokenauth="true";`. They take precedence over the SCRAM credential of the environment
3. renews the token for 1 hour (`renew --renew-time-period 3600000`): its expiry date becomes now + 1 hour. The renew period is capped at `delegation.token.expiry.time.ms` (24 hours by default): a 48 hours renew right after the creation left the date unchanged
4. expires the token right away (`expire --expiry-time-period -1`): it is no longer listed, and a producer that logs in with it is refused with an authentication error

## Use it in a repro

```bash
# a token for the principal of the CLI, with a renewer
playground broker delegation-token create --renewer-principal User:alice
playground broker delegation-token describe --owner-principal User:client

# the client of the token
playground topic produce -t <topic> --nb-messages 10 --producer-property 'sasl.jaas.config=org.apache.kafka.common.security.scram.ScramLoginModule required username="<token id>" password="<HMAC>" tokenauth="true";'
playground topic consume --topic <topic> --consumer-property 'sasl.jaas.config=org.apache.kafka.common.security.scram.ScramLoginModule required username="<token id>" password="<HMAC>" tokenauth="true";'

# renew, expire
playground broker delegation-token renew --hmac <HMAC>
playground broker delegation-token expire --hmac <HMAC>
```

Notes from the docs: a client can only create a token for itself; token requests (create, renew, expire, describe) must come from a SASL or SSL authenticated client, and are refused from a client that logged in with a token; only the owner and the renewers of a token can renew or expire it.

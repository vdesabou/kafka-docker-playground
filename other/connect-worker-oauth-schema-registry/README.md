# Connect worker with OAuth to Kafka and Schema Registry, without RBAC

## Objective

Run a Kafka Connect worker that authenticates with **OAuth (OIDC)** to *both* the Kafka brokers *and* the Schema Registry REST API, with **no RBAC**: only authentication (a valid token of the identity provider is required), no authorizer and no role bindings.

The brokers already use OAuth in the [`sasl-oauthbearer`](../../environment/sasl-oauthbearer/README.md) environment (Keycloak as identity provider). This example adds:

* OAuth on the Schema Registry REST API — the question "can I protect Schema Registry with OAuth but keep it simple, without standing up MDS and RBAC?" The answer is yes, with the Jetty `AuthenticationHandler` and the `oauthbearer.*` validation, nothing else.
* the bearer token the Connect worker uses to reach Schema Registry (`value.converter.bearer.auth.*`).

For the full RBAC version (MDS, role bindings, authorization), see [`environment/rbac-oauth`](../../environment/rbac-oauth/README.md).

## Prerequisites

* CP 7.7 or later (OAuth authentication of the Schema Registry REST API). The script exits with code 111 otherwise.
* `sasl-oauthbearer` environment only.

## How to run

```bash
playground run -f connect-worker-oauth-schema-registry.sh
```

## What the script does

1. Starts the `sasl-oauthbearer` environment with `docker-compose.sasl-oauthbearer.yml`, which turns on OAuth on Schema Registry and the bearer auth of the worker.
2. Calls the Schema Registry REST API without a token: **HTTP 401**.
3. Gets a token from Keycloak (`client_credentials`, client `client`) and calls it again: **HTTP 200**.
4. Creates a `datagen` source that inherits the worker's `AvroConverter`: the worker registers the value schema in Schema Registry using *its own* token, which only works if its bearer auth is correct.
5. Reads the registered subject back with a token.

## Schema Registry configuration (authentication only, no RBAC)

```yaml
SCHEMA_REGISTRY_REST_SERVLET_INITIALIZOR_CLASSES: io.confluent.common.security.jetty.initializer.AuthenticationHandler
SCHEMA_REGISTRY_OAUTHBEARER_JWKS_ENDPOINT_URL: http://keycloak:8080/realms/kafka/protocol/openid-connect/certs
SCHEMA_REGISTRY_OAUTHBEARER_EXPECTED_ISSUER: http://keycloak:8080/realms/kafka
SCHEMA_REGISTRY_OAUTHBEARER_EXPECTED_AUDIENCE: kafka
SCHEMA_REGISTRY_OAUTHBEARER_SUB_CLAIM_NAME: azp
```

The validation keys are the same as on the brokers of the environment: a token is accepted if it is signed by the JWKS of the realm, carries the issuer `http://keycloak:8080/realms/kafka` and the audience `kafka`. The principal is the `azp` claim (the client id), but it is only logged here — there is no authorizer to use it.

## Connect worker configuration

The worker reaches the brokers with OAuth (inherited from the environment). The new part is its Schema Registry client, on the value converter:

```yaml
CONNECT_VALUE_CONVERTER_BEARER_AUTH_CREDENTIALS_SOURCE: OAUTHBEARER
CONNECT_VALUE_CONVERTER_BEARER_AUTH_ISSUER_ENDPOINT_URL: http://keycloak:8080/realms/kafka/protocol/openid-connect/token
CONNECT_VALUE_CONVERTER_BEARER_AUTH_CLIENT_ID: connect
CONNECT_VALUE_CONVERTER_BEARER_AUTH_CLIENT_SECRET: connect-secret
```

`bearer.auth.credentials.source=OAUTHBEARER` makes the Schema Registry client fetch its own token from the identity provider (client credentials grant). The alternative is `SASL_OAUTHBEARER_INHERIT`, which reuses the Kafka client's OAuth settings instead of repeating them.

## Good to know

* **Authentication is not authorization.** Without RBAC, *any* valid token of the realm is accepted — every client of Keycloak can read and write every subject. To restrict who can do what, you need the RBAC layer (`confluent.schema.registry.authorizer.class`, `confluent.schema.registry.auth.mechanism=JETTY_AUTH`) and the MDS of a RBAC cluster, which is the `rbac-oauth` environment. Do **not** set those two keys here: they need MDS and the worker would not start.

* **The issuer in the token is the Docker-internal URL.** Keycloak is published on the host as `localhost:8180`, but `KC_HOSTNAME=http://keycloak:8080` makes every token carry `iss=http://keycloak:8080/realms/kafka`, whatever host asked for it. So a token fetched from `localhost:8180` is accepted by a Schema Registry that expects `http://keycloak:8080/realms/kafka` — which is why the script can get a token from the host and still use it.

* **CP 8.x (Kafka 4.x) only trusts allow-listed OAuth URLs** (`-Dorg.apache.kafka.sasl.oauthbearer.allowed.urls`). The environment already lists the Keycloak token and certs endpoints in `KAFKA_OPTS`, and the bearer auth of the worker uses the same token endpoint, so nothing else is needed.

* **A connector that overrides `value.converter` drops the worker's `value.converter.*`.** When a connector sets its own `value.converter` class, Kafka Connect configures that converter from the connector's `value.converter.*` only — the worker's `value.converter.bearer.auth.*` are ignored, the Schema Registry client falls back to `bearer.auth.credentials.source=STATIC_TOKEN` with no token, and every call is `401`. So the `datagen` connector here sets **no** `value.converter`: it inherits the worker's AvroConverter *and* its bearer auth. A connector that must set its own converter has to repeat the `value.converter.bearer.auth.*` keys in its own config.

* **`value.subject.name.strategy` is pinned to `TopicNameStrategy`** (on the worker converter). The default strategy of this CP version first calls the Stream Catalog association endpoint, which the bearer auth is not applied to, so it returns `401` and the task dies with `Failed to serialize Avro data ... RestClientException: Unauthorized; error code: 401`. `TopicNameStrategy` only registers and looks up `<topic>-value`.

* **The REST APIs of Connect and Control Center are not authenticated here**, exactly as in the `sasl-oauthbearer` environment. This example secures Schema Registry, not the Connect REST API — for that, see [`other/connect-rest-api-mtls-basic-auth`](../connect-rest-api-mtls-basic-auth/README.md).

# Control Center SSO with OIDC (Keycloak)

## Objective

Quickly test [SSO for Control Center using OIDC](https://docs.confluent.io/platform/current/security/authentication/sso-for-c3/configure-sso-using-oidc.html): users log in to Control Center through an OIDC identity provider ([Keycloak](https://www.keycloak.org/)), with the authorization code flow, and get a session of MDS whose principal is used by the role bindings.

## Requirements

| What | Minimum | Source |
| --- | --- | --- |
| RBAC on the cluster | required | "Confirm role-based access control (RBAC) is enabled on your cluster." ([Configure SSO for Control Center using OIDC](https://docs.confluent.io/platform/current/security/authentication/sso-for-c3/configure-sso-using-oidc.html)) |
| Control Center of CP 8 (next-gen) | CP 8.0 (the script exits with code 111, skipped, before) | "This documentation covers Control Center, the version included with Confluent Platform 8.0 and later." ([Control Center docs](https://docs.confluent.io/control-center/current/overview.html)) |

The example always starts the `rbac-sasl-plain` environment (RBAC with LDAP, and Control Center): SSO only applies to the Control Center logins, MDS keeps LDAP for the services. The Ansible docs: "This configuration applies only to Control Center and Confluent CLI. It does not require enabling OAuth/OIDC authentication cluster-wide for Kafka brokers or other Confluent Platform components." (`rbac-oauth` starts without Control Center.)

## Setup

`docker-compose.rbac-sasl-plain.yml` adds:

* Keycloak, realm `c3` ([keycloak/c3-realm.json](keycloak/c3-realm.json)): confidential client `c3-sso` (authorization code flow, redirect URIs of Control Center, a group membership mapper `groups` in the ID token with the full group path, the client scope `offline_access`), users `alice` / `alice-secret` (group `/c3-admins`) and `bob` / `bob-secret`, both with the realm role `offline_access`. MDS asks for `scope=openid offline_access profile` (refresh tokens): without that role, Keycloak refuses the code exchange and the broker logs `ERROR Got bad request status from IdP: {"error":"not_allowed","error_description":"Offline tokens not allowed for the user or client"} (io.confluent.oidc.services.OidcTokenService)`
* on the broker (MDS):

  ```properties
  confluent.metadata.server.sso.mode=oidc
  confluent.oidc.idp.issuer=http://localhost:8180/realms/c3
  confluent.oidc.idp.jwks.endpoint.uri=http://keycloak:8080/realms/c3/protocol/openid-connect/certs
  confluent.oidc.idp.authorize.base.endpoint.uri=http://localhost:8180/realms/c3/protocol/openid-connect/auth
  confluent.oidc.idp.token.base.endpoint.uri=http://keycloak:8080/realms/c3/protocol/openid-connect/token
  confluent.oidc.idp.client.id=c3-sso
  confluent.oidc.idp.client.secret=c3-sso-secret
  confluent.oidc.idp.groups.claim.name=groups
  confluent.oidc.idp.groups.claim.scope=profile
  confluent.oidc.idp.sub.claim.name=preferred_username
  confluent.oidc.idp.refresh.token.enabled=true
  ```

* on Control Center: `confluent.controlcenter.auth.sso.mode=oidc`

Things to know:

* Two URLs of Keycloak: the browser is redirected to `http://localhost:8180` (the authorize endpoint, and the issuer of the tokens: `KC_HOSTNAME`), while MDS calls `http://keycloak:8080` from the broker container for the token and JWKS endpoints (`KC_HOSTNAME_BACKCHANNEL_DYNAMIC=true`). The issuer configured in MDS must be the `iss` of the tokens
* `confluent.oidc.idp.sub.claim.name=preferred_username`: the principal is `User:alice`, not the UUID that Keycloak puts in `sub`
* `confluent.oidc.idp.groups.claim.scope=profile`: MDS asks for a scope for the groups claim, and the realm has no client scope `groups` (Keycloak would answer `invalid_scope`). The groups claim comes from the group membership mapper of the client
* an SSO user still needs role bindings: the script gives `SystemAdmin` on the Kafka cluster to `User:alice`
* the callback of Control Center, to register in the client of the identity provider: `/api/metadata/security/1.0/oidc/authorization-code/callback`
* group-based role bindings on KRaft also need `listener.name.<listener>.principal.builder.class=io.confluent.kafka.security.authenticator.OAuthKafkaPrincipalBuilder` on the controllers (docs), not set here: the example uses a role binding on the user

## How to run

```bash
playground run -f control-center-sso<tab>
```

Then open [http://localhost:9021](http://localhost:9021), click **Log in via SSO**, and log in as `alice` / `alice-secret`. The Keycloak admin console is [http://localhost:8180/admin](http://localhost:8180/admin) (`admin` / `admin`).

## What the script does

The login is a browser flow: the script plays the browser with `curl` from the host (no `playground` command drives an OIDC login).

1. Keycloak's discovery document `http://localhost:8180/realms/c3/.well-known/openid-configuration` has the issuer configured in MDS (the back channel of MDS to `http://keycloak:8080` is proven by step 5, the code exchange)
2. `playground rbac role-binding create --principal User:alice --role SystemAdmin --scope kafka`
3. `GET http://localhost:9021/api/metadata/security/1.0/oidc/authenticate?caller=http://localhost:9021/api/metadata` (what the **Log in via SSO** button does: `caller` is the base URL of the MDS proxy of Control Center, and MDS builds the callback from it): Control Center redirects to the authorization endpoint of Keycloak with `client_id=c3-sso` and the callback `http://localhost:9021/api/metadata/security/1.0/oidc/authorization-code/callback`
4. the login form of Keycloak is posted with `alice` / `alice-secret`: Keycloak redirects to the callback of Control Center with an authorization code
5. the callback exchanges the code for the tokens of alice (MDS calls the token endpoint of Keycloak) and opens the session: cookie `auth_token`, a JWT of MDS whose subject is `alice`
6. that session token works on the MDS API (`GET /security/1.0/roles`: HTTP 200 with it)

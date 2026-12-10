# External config providers with Kafka Connect

## Objective

Keep the secrets of a connector out of its configuration, with the three [`ConfigProvider`](https://docs.confluent.io/platform/current/connect/security.html#externalizing-secrets) implementations a self-managed worker uses most:

| Provider | Class | Reference in a connector configuration | Where the secret lives |
| --- | --- | --- | --- |
| `env` | `org.apache.kafka.common.config.provider.EnvVarConfigProvider` | `${env:HTTP_BASIC_AUTH_PASSWORD}` | an environment variable of the worker |
| `directory` | `org.apache.kafka.common.config.provider.DirectoryConfigProvider` | `${directory:/secrets:http-basic-auth-password}` | one file per key, as a Kubernetes or Docker secret is mounted |
| `vault` | `io.confluent.csid.config.provider.vault.VaultConfigProvider` | `${vault:secret/connect:http-basic-auth-password}` | HashiCorp Vault |

The first two are part of Apache Kafka, nothing to install. The third is [`confluentinc/csid-secrets-provider-vault`](https://www.confluent.io/hub/confluentinc/csid-secrets-provider-vault) from Confluent Hub, installed by the script.

[`other/secrets-management`](../secrets-management/README.md) covers the other approach, Confluent secret protection (`confluent secret file encrypt`), and [`other/connect-secret-registry`](../connect-secret-registry/README.md) the Connect Secret Registry.

## How to run

```bash
playground run -f start.sh
```

Plaintext environment only: the providers are declared on the `connect` container of `docker-compose.plaintext.yml`.

## What the script does

1. Writes `secrets/http-basic-auth-password` (the file the `directory` provider reads). It is gitignored: no secret is in the repository.
2. Installs the Vault config provider from Confluent Hub into the `confluent-hub` folder shared with the worker.
3. Starts the plaintext environment with a `vault` container (dev mode) and `http-service-basic-auth`, an HTTP endpoint protected with basic authentication (`admin` / `password`).
4. Writes the secret in Vault: `vault kv put secret/connect http-basic-auth-password=password`.
5. Creates three HTTP Sink connectors, identical except for the way `connection.password` is resolved, one per provider.
6. Checks that the configuration kept by the worker (the `connect-configs` topic) still holds the `${...}` references and not the password (the REST API can't show it: `GET /connectors/<name>/config` masks password values, references included, as `"connection.password": "••••••••••••"`), and that the 9 records reached the HTTP endpoint — which they only can if the three references resolved to the right password, since the endpoint answers `401` otherwise.

## The worker configuration

```yaml
CONNECT_CONFIG_PROVIDERS: env,directory,vault
CONNECT_CONFIG_PROVIDERS_ENV_CLASS: org.apache.kafka.common.config.provider.EnvVarConfigProvider
CONNECT_CONFIG_PROVIDERS_ENV_PARAM_ALLOWLIST_PATTERN: "HTTP_.*"
CONNECT_CONFIG_PROVIDERS_DIRECTORY_CLASS: org.apache.kafka.common.config.provider.DirectoryConfigProvider
CONNECT_CONFIG_PROVIDERS_DIRECTORY_PARAM_ALLOWED_PATHS: /secrets
CONNECT_CONFIG_PROVIDERS_VAULT_CLASS: io.confluent.csid.config.provider.vault.VaultConfigProvider
CONNECT_CONFIG_PROVIDERS_VAULT_PARAM_VAULT_ADDRESS: http://vault:8200
CONNECT_CONFIG_PROVIDERS_VAULT_PARAM_VAULT_AUTH_METHOD: Token
CONNECT_CONFIG_PROVIDERS_VAULT_PARAM_VAULT_AUTH_TOKEN: playground-root-token
```

The name after `config.providers.` is free: it is what `${<name>:...}` refers to. `file` is already declared by the playground (`FileConfigProvider`), which is why several examples use `${file:/data:...}`.

## Good to know

* **The Vault token parameter is `vault.auth.token`**, although the examples of the [documentation of the provider](https://confluentinc.github.io/csid-secrets-providers/guides/plugins/hashicorp_vault) use `vault.token`. With `vault.token` the worker does not start at all:

```text
org.apache.kafka.common.config.ConfigException: Exception during initial authentication
	at io.confluent.csid.config.provider.vault.VaultClientImpl.authenticateVault(VaultClientImpl.java:171)
Caused by: io.github.jopenlibs.vault.VaultException: Vault responded with HTTP status code: 403
```

  The address and the token also fall back to the `VAULT_ADDR` and `VAULT_TOKEN` environment variables of the worker.

* **A provider is configured on the worker, so it is a restart to add one**, and it applies to every connector of that worker. The references are resolved in memory each time a task starts: the secret is never written to the `connect-configs` topic, and never returned by the REST API.

* **Restrict what a provider can read.** `allowlist.pattern` (env) and `allowed.paths` (directory) are optional, and without them any connector configuration can read *every* environment variable of the worker, or *any* file of its container — including `/etc/kafka/secrets`. The example sets both.

* The Vault provider polls Vault every `polling.interval.seconds` (300 by default, `polling.enabled=true`): a rotated secret is picked up without recreating the connector, which the `env` and `directory` providers cannot do.

* The reference syntax is `${<provider>:<path>:<key>}`. For Vault, `<path>` is the path of the secret in the KV engine (`secret/connect`) and `<key>` a field of that secret; the KV version is 2 by default (`vault.secrets.version`).

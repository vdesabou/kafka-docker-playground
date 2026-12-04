# Connect REST API with mTLS and basic authentication

## Description

The Connect REST API (port `8083`) is secured twice, on top of the `https://` listener of
[environment/2way-ssl](../../environment/2way-ssl/README.md):

- **mTLS**: `listeners.https.ssl.client.auth=required`, a client certificate signed by a trusted CA is required
- **basic authentication**: `rest.extension.classes=org.apache.kafka.connect.rest.basic.auth.extension.BasicAuthSecurityRestExtension`,
  users and passwords in a properties file read by the `PropertyFileLoginModule` of the JAAS section `KafkaConnect`

```yaml
CONNECT_LISTENERS_HTTPS_SSL_CLIENT_AUTH: required
CONNECT_LISTENERS_HTTPS_SSL_KEYSTORE_LOCATION: /etc/kafka/secrets/kafka.connect.keystore.jks
CONNECT_LISTENERS_HTTPS_SSL_KEYSTORE_PASSWORD: confluent
CONNECT_LISTENERS_HTTPS_SSL_KEY_PASSWORD: confluent
CONNECT_LISTENERS_HTTPS_SSL_TRUSTSTORE_LOCATION: /etc/kafka/secrets/kafka.connect.truststore.jks
CONNECT_LISTENERS_HTTPS_SSL_TRUSTSTORE_PASSWORD: confluent
CONNECT_REST_EXTENSION_CLASSES: org.apache.kafka.connect.rest.basic.auth.extension.BasicAuthSecurityRestExtension
KAFKA_OPTS: "-Djava.security.auth.login.config=/tmp/connect-rest-jaas.conf"
```

```text
KafkaConnect {
  org.apache.kafka.connect.rest.basic.auth.extension.PropertyFileLoginModule required
  file="/tmp/connect-rest.password";
};
```

```properties
admin: admin-secret
```

> [!IMPORTANT]
> The `listeners.https.` prefix is all or nothing: as soon as one `listeners.https.ssl.*` setting is set, the REST
> server ignores the top-level `ssl.*` settings (`RestServer` reads them with `valuesWithPrefixAllOrNothing("listeners.https.")`,
> checked in the connect-runtime jar of CP 8.4.1). Setting only `listeners.https.ssl.client.auth=required` drops the
> keystore and truststore of the REST server: repeat them with the prefix, as here.

The script checks with `curl` from the host, each call failing a different way:

| Request | Result |
| --- | --- |
| no client certificate (credentials given) | TLS handshake refused: `curl: (56) OpenSSL SSL_read: OpenSSL/3.5.9: error:0A00045C:SSL routines::tlsv13 alert certificate required, errno 0` (macOS LibreSSL: `error:1404C45C:SSL routines:ST_OK:reason(1116)`) |
| client certificate, no credentials | `HTTP 401` |
| client certificate, wrong password | `HTTP 401` |
| client certificate and credentials | `HTTP 200` |

Then it creates a `FileStreamSinkConnector` with `playground connector create-or-update`, through the secured REST API.

## How the playground CLI authenticates

On `2way-ssl` and `sasl-ssl`, the CLI already calls `https://localhost:8083` with the client certificate of the
environment (`--cert connect.certificate.pem --key connect.key --cacert snakeoil-ca-1.crt`). For basic
authentication, it adds `-u <user>:<password>` when the `connect` container (`connect2`, `connect3` for ports `8283`,
`8383`) has the environment variable `PLAYGROUND_CONNECT_REST_BASIC_AUTH`:

```yaml
PLAYGROUND_CONNECT_REST_BASIC_AUTH: "admin:admin-secret"
```

The variable is read from the running container with `docker inspect`, so the credentials go away with the
environment. Without it, `playground start-environment` waits for the REST API until it gives up (every call gets
`HTTP 401`).

Not covered here: several workers (requests forwarded to the leader), and Control Center, which this example does not
configure for the secured Connect REST API.

## How to run

```bash
playground run -f connect-rest-api-mtls-basic-auth.sh
```

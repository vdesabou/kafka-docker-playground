# Elasticsearch Sink connector

## Objective

Quickly test the [Elasticsearch Sink](https://docs.confluent.io/kafka-connectors/elasticsearch/current/overview.html) connector.

## Prerequisites

With CP 8.x, the minimal supported connector version is `14.1.0` (the script exits with code 111 otherwise).

The Elasticsearch version depends on the connector version:

- connector 16.0.0 and later (Elasticsearch Java API Client, supports Elasticsearch 8.x and 9.x): Elasticsearch `9.3.0`
- connector before 16.0.0 (High Level REST Client 7.17, supports Elasticsearch 7.x and 8.x): Elasticsearch `8.18.2`

| Variable | Description |
| --- | --- |
| `ELASTIC_VERSION` | Optional: Elasticsearch version to use instead of the default above |

## How to run

```bash
playground run -f elasticsearch-sink.sh
```

| Script | Description |
| --- | --- |
| `elasticsearch-sink.sh` | Elasticsearch Sink connector writing to a local Elasticsearch container |
| `elasticsearch-sink-kerberos.sh` | Kerberos (SPNEGO) authentication against an MIT KDC, no password, security enabled with a trial licence ([details](#kerberos-setup-details)) |

## What the script does

1. Picks the Elasticsearch version from the connector version (also detected from `--connector-zip` / `--connector-jar` file names) and starts the environment.
2. Produces 10 Avro records to topic `test-elasticsearch-sink` with `playground topic produce`.
3. Creates the `elasticsearch-sink` connector with `key.ignore=true` and `connection.url=http://elasticsearch:9200`.
4. Queries `http://localhost:9200/test-elasticsearch-sink/_search` and checks that the records are indexed.

## Kerberos setup details

`elasticsearch-sink-kerberos.sh` authenticates the connector with Kerberos (SPNEGO) instead of a user name and a password:

```json
"connection.url": "http://elasticsearch.kerberos-demo.local:9200",
"kerberos.user.principal": "connectuser@EXAMPLE.COM",
"kerberos.keytab.path": "/shared/connectuser.keytab"
```

There is no `connection.username` and no `connection.password`. The keytab file name must end with `.keytab`.

> [!IMPORTANT]
> **The Kerberos realm is a Platinum feature of Elasticsearch**, not Basic. The example starts the cluster with a
> self-generated trial licence (`xpack.license.self_generated.type=trial`), which enables every feature for 30 days.
> The trial starts with the container, so every run of the example starts a new one. A cluster whose data is kept
> for more than 30 days stops authenticating Kerberos users, and outside this example the Kerberos realm needs a
> Platinum or Enterprise subscription.

A plain MIT KDC is enough, the same image as `connect/connect-jdbc-oracle19-source` (`kerberos/kdc-server/` of that
folder, with `SERVICE_NAME=HTTP`). It creates two principals and exports their keytabs and `krb5.conf` to a volume
shared with the other containers:

| Principal | Used by |
| --- | --- |
| `HTTP/elasticsearch.kerberos-demo.local@EXAMPLE.COM` | Elasticsearch, the form it expects for SPNEGO |
| `HTTP/elasticsearch@EXAMPLE.COM` | Elasticsearch too (same `HTTP.keytab`, `SERVICE_EXTRA_HOSTNAMES`), for podman |
| `connectuser@EXAMPLE.COM` | the connector, through its keytab |

> [!NOTE]
> The HTTP client of the connector does not ask for a ticket for the host name of `connection.url`: it asks for
> `HTTP/<canonical name>`, the name a reverse DNS lookup of the Elasticsearch IP returns. That is
> `elasticsearch.kerberos-demo.local` on docker, but only `elasticsearch` on podman, so without the second principal
> the connector fails on podman with `Server not found in Kerberos database (7) - LOOKING_UP_SERVER` in the Connect
> log and `status: 401` in the validation error.

The realm is configured in the `command` of [`docker-compose.plaintext.kerberos.yml`](docker-compose.plaintext.kerberos.yml):

```text
-Expack.license.self_generated.type=trial
-Expack.security.enabled=true
-Expack.security.authc.realms.kerberos.kerb1.order=3
-Expack.security.authc.realms.kerberos.kerb1.keytab.path=kerberos/HTTP.keytab
-Expack.security.authc.realms.kerberos.kerb1.remove_realm_name=false
```

`keytab.path` is relative to the configuration directory, where the shared volume is mounted (`config/kerberos`), next to
the `krb5.conf` given to the JVM with `-Djava.security.krb5.conf`. Elasticsearch waits for the KDC to have exported the
keytab before it starts, and the host name of the URL has to match the service principal.

A Kerberos user has no role by default. The principal is the user name (`connectuser@EXAMPLE.COM`, as
`remove_realm_name` is `false`), so the example creates a role with the privileges the connector documents (`monitor` on
the cluster, `create_index`, `read`, `write` and `view_index_metadata` on the indices) and maps the principal to it with
`POST /_security/role_mapping`. The example then checks:

- `GET /_license` returns `"type" : "trial"`;
- an unauthenticated request is answered with `WWW-Authenticate: Negotiate`, which is what the Kerberos realm sends;
- the 10 records are indexed, by a connector that has no password to authenticate with.

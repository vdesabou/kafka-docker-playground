# RBAC cluster registry

## Objective

Quickly test the [cluster registry](https://docs.confluent.io/platform/current/security/cluster-registry.html) of the Metadata Service (MDS): register a Confluent Platform cluster with a name of your choosing, and use that name in RBAC role bindings instead of the cluster id (`{"clusterName": "<name>"}` as scope).

From the docs: the cluster name is an alias ("Changing the name of a cluster does not change any role bindings that include that cluster"). The first registration of a cluster needs the MDS super.user or SystemAdmin on the MDS cluster, the next ones SystemAdmin or ClusterAdmin on the cluster. Names can only contain English letters, digits, `_` and `-`, and are case-sensitive. The hosts registered should only be ports that support RBAC token authentication: the `TOKEN` listener (`broker:10091`) of the rbac-sasl-plain environment.

## How to run

```bash
playground run -f rbac-cluster-registry<tab>
```

It always starts the `rbac-sasl-plain` environment (the script exits with code 111, skipped, on cfk and ccloud, or before CP 6.0).

## What the script does

It uses the [`playground rbac`](https://kafka-docker-playground.io/#/playground%20rbac) commands, which call the MDS REST API as `superUser`:

1. registers the Kafka cluster as `playground-kafka` (`playground rbac cluster-registry register --cluster-name playground-kafka`: `POST /security/1.0/registry/clusters` with the Kafka cluster id from MDS, host `broker:10091`, protocol `SASL_PLAINTEXT`), and checks that `playground rbac cluster-registry list` shows it with the Kafka cluster id
2. adds two LDAP users without any role binding, `registryApp` and `registryOther` (`playground rbac user add`), creates topic `registry-demo`, and checks that `registryApp` can't write to it (`TopicAuthorizationException`)
3. creates a role binding with the cluster name: `playground rbac role-binding create --principal User:registryApp --role DeveloperWrite --resource Topic:registry-demo --cluster-name playground-kafka`, and checks that it is listed with the scope of the cluster name (`role-binding list --cluster-name playground-kafka`) and with the scope of the cluster id (`role-binding list --scope kafka`)
4. checks that `registryApp` can now write to `registry-demo`, and `registryOther` still can't (`TopicAuthorizationException`)
5. unregisters the cluster (`playground rbac cluster-registry unregister`) and checks that it is gone. It then lists the role bindings of `registryApp` with the scope of the cluster id, to show what is left of the one created with the name (shown, not asserted)

## Use it in a repro

```bash
# register a cluster, list the cluster registry
playground rbac cluster-registry register --cluster-name <name> [--type kafka|schema-registry|connect|ksqldb] [--hosts host:port,…] [--protocol …]
playground rbac cluster-registry list [--cluster-name <name>] [--json]

# role bindings on a registered cluster
playground rbac role-binding create --principal User:<u> --role DeveloperRead --resource Topic:<t> --cluster-name <name>
playground rbac role-binding list --principal User:<u> --cluster-name <name>

# unregister
playground rbac cluster-registry unregister --cluster-name <name>
```

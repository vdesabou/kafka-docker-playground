# SASL/SCRAM-SHA-256

## Description

This is a deployment with no encryption but with SASL/SCRAM-SHA-256 authentication:

* 1 zookeeper
* 1 broker
* 1 connect
* 1 schema-registry
* 1 control-center

## How to run

Simply run:

```
$ just use <playground run> command and search for start.sh in this folder
```

## SCRAM users

The users `broker`, `connect`, `schemaregistry`, `ksqldb` and `client` (SCRAM-SHA-256 and SCRAM-SHA-512, passwords in
`start.sh`) are created:

* in KRaft mode with CP 7.5 or later, when the storage of the controllers is formatted: `kraft/format-with-scram-users.sh`
  (the command of the controllers in `docker-compose-kraft.yml`) adds `--add-scram` options to the `kafka-storage format`
  of the image, so the cluster starts with SASL/SCRAM right away:

  ```text
  ===> SCRAM users added to the storage format: broker connect schemaregistry ksqldb client (SCRAM-SHA-256, SCRAM-SHA-512)
  ```

* otherwise (ZooKeeper mode, older KRaft), with `kafka-configs` on a first start without SASL, before the containers are
  recreated with SASL/SCRAM.

List them with `playground broker scram list`.

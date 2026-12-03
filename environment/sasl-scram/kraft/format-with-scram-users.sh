#!/bin/bash
# Command of the KRaft controllers of the sasl-scram environment (docker-compose-kraft.yml): the SCRAM users are written in
# the metadata log when the storage is formatted (kafka-storage format --add-scram), so they exist as soon as the
# controllers start. Without it, start.sh creates them with kafka-configs once the brokers are up, and what runs on the
# controllers before that (the balancer of Self-Balancing Clusters) fails to authenticate to the brokers.
#
# The image formats the storage in /etc/confluent/docker/ensure: its kafka-storage format call gets the --add-scram
# options, then the usual entrypoint runs. --add-scram is ignored by an already formatted storage (--ignore-formatted)
# and needs a kafka-storage that has it (Apache Kafka 3.5, CP 7.5): otherwise the controller starts as before.

ensure=/etc/confluent/docker/ensure

if kafka-storage format --help 2>&1 | grep -q -- "--add-scram" && ! grep -q -- "--add-scram" "$ensure"
then
  scram_args=""
  # user:password, the same users and passwords as the kafka-configs calls of start.sh
  for user in broker:broker connect:connect-secret schemaregistry:schemaregistry-secret ksqldb:ksqldb-secret client:client-secret
  do
    for mechanism in SCRAM-SHA-256 SCRAM-SHA-512
    do
      scram_args="${scram_args} --add-scram '${mechanism}=[name=${user%%:*},password=${user#*:}]'"
    done
  done
  # format_args is a bash array of the ensure script: add the options just before the kafka-storage format line
  sed -i "s|^kafka-storage format |format_args+=(${scram_args} )\nkafka-storage format |" "$ensure"
  echo "===> SCRAM users added to the storage format: broker connect schemaregistry ksqldb client (SCRAM-SHA-256, SCRAM-SHA-512)"
fi

exec /etc/confluent/docker/run

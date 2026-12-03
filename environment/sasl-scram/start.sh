#!/bin/bash

set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

verify_docker_and_memory

check_docker_compose_version
check_bash_version
check_and_update_playground_version

nb_connect_services=0
ENABLE_DOCKER_COMPOSE_FILE_OVERRIDE=""
DOCKER_COMPOSE_FILE_OVERRIDE=$1
if [ -f "${DOCKER_COMPOSE_FILE_OVERRIDE}" ]
then
  ENABLE_DOCKER_COMPOSE_FILE_OVERRIDE="-f ${DOCKER_COMPOSE_FILE_OVERRIDE}"
  set +e
  nb_connect_services=$(grep -Ec "connect[0-9]+:" ${DOCKER_COMPOSE_FILE_OVERRIDE})
  set -e
  check_arm64_support "${DIR}" "${DOCKER_COMPOSE_FILE_OVERRIDE}"
fi
set_profiles
# KRaft: the controllers reach the brokers through their inter-broker listener (balancer of Self-Balancing Clusters), so they
# need its protocol and credentials: environment/sasl-scram/docker-compose-kraft.yml (not in ZooKeeper mode, it has no controller)
if [ -n "$KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE" ]
then
  KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE="${KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE} -f ${DIR}/../../environment/sasl-scram/docker-compose-kraft.yml"
fi

if [ ! -z $ENABLE_KRAFT ]
then
  # KRAFT mode
  INITIAL_CONTAINER_LIST="controller broker"
  # the 3 voters of --enable-multiple-controllers: the quorum needs 2 of them
  INITIAL_CONTAINER_LIST="${INITIAL_CONTAINER_LIST} ${controller_nodes_containers}"
else
  # Zookeeper mode
  INITIAL_CONTAINER_LIST="zookeeper broker"
  # the 3 nodes of --enable-multiple-controllers: the ensemble needs 2 of them
  INITIAL_CONTAINER_LIST="${INITIAL_CONTAINER_LIST} ${controller_nodes_containers}"
fi

# Support selective service startup via START_SERVICES env var
# Format: "service1 service2 service3"
SERVICES_ARGS=""
if [[ -n "$START_SERVICES" ]]
then
  SERVICES_ARGS="$START_SERVICES"
  log "🔍 Starting only services: $START_SERVICES"
fi

docker compose -f ../../environment/plaintext/docker-compose.yml ${KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE} ${TELEMETRY_DOCKER_COMPOSE_FILE_OVERRIDE} -f ../../environment/sasl-scram/docker-compose.yml ${ENABLE_DOCKER_COMPOSE_FILE_OVERRIDE}  ${profile_control_center_command} ${profile_ksqldb_command} ${profile_zookeeper_command}  ${profile_grafana_command} ${profile_conduktor_command} ${profile_kafka_nodes_command} ${profile_controller_nodes_command} ${profile_connect_nodes_command} build

# Only run 'down' if we're NOT skipping container stop (--no-stop not set)
if [[ -z "$NO_STOP" ]]
then
  docker compose -f ../../environment/plaintext/docker-compose.yml ${KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE} ${TELEMETRY_DOCKER_COMPOSE_FILE_OVERRIDE} -f ../../environment/sasl-scram/docker-compose.yml ${ENABLE_DOCKER_COMPOSE_FILE_OVERRIDE}  ${profile_control_center_command} ${profile_ksqldb_command} ${profile_zookeeper_command}  ${profile_grafana_command} ${profile_conduktor_command} ${profile_kafka_nodes_command} ${profile_controller_nodes_command} ${profile_connect_nodes_command} down -v --remove-orphans
fi

# KRaft with CP 7.5 or later: the controllers format their storage with the SCRAM users (kafka-storage format --add-scram,
# kraft/format-with-scram-users.sh in docker-compose-kraft.yml), so the cluster starts with SASL/SCRAM right away.
# Otherwise (ZooKeeper, or an older KRaft), the cluster starts without SASL first, the users are created with
# kafka-configs, then the containers are recreated with SASL/SCRAM. In KRaft, that first start gave the controllers
# brokers without the SASL_PLAINTEXT listener: the balancer of Self-Balancing Clusters failed and never retried
if [ ! -z $ENABLE_KRAFT ] && version_gt ${TAG} "7.4.99"
then
  log "🔑 the SCRAM users are created when the storage of the controllers is formatted (kafka-storage format --add-scram)"
else
  docker compose -f ../../environment/plaintext/docker-compose.yml ${KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE} ${TELEMETRY_DOCKER_COMPOSE_FILE_OVERRIDE} ${ENABLE_DOCKER_COMPOSE_FILE_OVERRIDE} ${profile_control_center_command} ${profile_ksqldb_command} ${profile_zookeeper_command}  ${profile_grafana_command} ${profile_kcat_command} ${profile_conduktor_command} ${profile_connect_nodes_command} ${profile_controller_nodes_command} up -d --quiet-pull --build ${INITIAL_CONTAINER_LIST} $SERVICES_ARGS

  # Creating the users
  if version_gt ${TAG} "6.0.99"
  then
    docker exec broker kafka-configs --bootstrap-server broker:9092 --alter --add-config 'SCRAM-SHA-256=[password=broker]' --entity-type users --entity-name broker
    docker exec broker kafka-configs --bootstrap-server broker:9092 --alter --add-config 'SCRAM-SHA-512=[password=broker]' --entity-type users --entity-name broker
    docker exec broker kafka-configs --bootstrap-server broker:9092 --alter --add-config 'SCRAM-SHA-256=[password=connect-secret]' --entity-type users --entity-name connect
    docker exec broker kafka-configs --bootstrap-server broker:9092 --alter --add-config 'SCRAM-SHA-512=[password=connect-secret]' --entity-type users --entity-name connect
    docker exec broker kafka-configs --bootstrap-server broker:9092 --alter --add-config 'SCRAM-SHA-256=[password=schemaregistry-secret]' --entity-type users --entity-name schemaregistry
    docker exec broker kafka-configs --bootstrap-server broker:9092 --alter --add-config 'SCRAM-SHA-512=[password=schemaregistry-secret]' --entity-type users --entity-name schemaregistry
    docker exec broker kafka-configs --bootstrap-server broker:9092 --alter --add-config 'SCRAM-SHA-256=[password=ksqldb-secret]' --entity-type users --entity-name ksqldb
    docker exec broker kafka-configs --bootstrap-server broker:9092 --alter --add-config 'SCRAM-SHA-512=[password=ksqldb-secret]' --entity-type users --entity-name ksqldb
    docker exec broker kafka-configs --bootstrap-server broker:9092 --alter --add-config 'SCRAM-SHA-256=[password=client-secret]' --entity-type users --entity-name client
    docker exec broker kafka-configs --bootstrap-server broker:9092 --alter --add-config 'SCRAM-SHA-512=[password=client-secret]' --entity-type users --entity-name client
  else
    docker exec broker kafka-configs --zookeeper zookeeper:2181 --alter --add-config 'SCRAM-SHA-256=[password=broker],SCRAM-SHA-512=[password=broker]' --entity-type users --entity-name broker
    docker exec broker kafka-configs --zookeeper zookeeper:2181 --alter --add-config 'SCRAM-SHA-256=[password=connect-secret],SCRAM-SHA-512=[password=connect-secret]' --entity-type users --entity-name connect
    docker exec broker kafka-configs --zookeeper zookeeper:2181 --alter --add-config 'SCRAM-SHA-256=[password=schemaregistry-secret],SCRAM-SHA-512=[password=schemaregistry-secret]' --entity-type users --entity-name schemaregistry
    docker exec broker kafka-configs --zookeeper zookeeper:2181 --alter --add-config 'SCRAM-SHA-256=[password=ksqldb-secret],SCRAM-SHA-512=[password=ksqldb-secret]' --entity-type users --entity-name ksqldb
    docker exec broker kafka-configs --zookeeper zookeeper:2181 --alter --add-config 'SCRAM-SHA-256=[password=client-secret],SCRAM-SHA-512=[password=client-secret]' --entity-type users --entity-name client
  fi
fi

docker compose -f ../../environment/plaintext/docker-compose.yml ${KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE} ${TELEMETRY_DOCKER_COMPOSE_FILE_OVERRIDE} -f ../../environment/sasl-scram/docker-compose.yml ${ENABLE_DOCKER_COMPOSE_FILE_OVERRIDE} ${profile_control_center_command} ${profile_ksqldb_command} ${profile_zookeeper_command}  ${profile_grafana_command} ${profile_kcat_command} ${profile_conduktor_command} ${profile_kafka_nodes_command} ${profile_controller_nodes_command} ${profile_connect_nodes_command} up -d --quiet-pull $SERVICES_ARGS
log "📝 To see the actual properties file, use cli command 'playground container get-properties -c <container>'"
command="source ${DIR}/../../scripts/utils.sh && docker compose -f ${DIR}/../../environment/plaintext/docker-compose.yml ${KRAFT_DOCKER_COMPOSE_FILE_OVERRIDE} ${TELEMETRY_DOCKER_COMPOSE_FILE_OVERRIDE} -f ${DIR}/../../environment/sasl-scram/docker-compose.yml ${ENABLE_DOCKER_COMPOSE_FILE_OVERRIDE} ${profile_control_center_command} ${profile_ksqldb_command} ${profile_zookeeper_command}  ${profile_grafana_command} ${profile_kcat_command} ${profile_conduktor_command} ${profile_kafka_nodes_command} ${profile_controller_nodes_command} ${profile_connect_nodes_command} up -d --quiet-pull $SERVICES_ARGS"
playground state set run.docker_command "$command"
playground state set run.environment "sasl-scram"
log "✨ If you modify a docker-compose file and want to re-create the container(s), run cli command 'playground container recreate'"

wait_container_ready

display_jmx_info
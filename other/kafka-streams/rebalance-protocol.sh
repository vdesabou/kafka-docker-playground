#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh
source ${DIR}/streams-functions.bash

# the streams rebalance protocol (KIP-1071, group.protocol=streams): the broker assigns the tasks of a streams group
if ! version_gt $TAG_BASE "8.1.99"
then
    logwarn "the streams rebalance protocol (KIP-1071) needs CP 8.2 or later (Apache Kafka 4.2) on the brokers"
    exit 111
fi
if ! version_gt $KAFKA_CLIENT_TAG "4.1.99"
then
    logwarn "the streams rebalance protocol (KIP-1071) needs Kafka Streams 4.2 or later (--client-version)"
    exit 111
fi

# the count topology with config/rebalance-protocol.properties (group.protocol=streams, application.id streams-rebalance-protocol)
export STREAMS_CONFIG=rebalance-protocol
start_streams_scenario count
APP=streams-rebalance-protocol

log "📤 Producing 1000 records to streams-input (6 partitions)"
playground topic produce --topic streams-input --nb-messages 1000 --value "record-%g" --value-format raw
wait_for_total_count streams-output 1000

log "🧬 The client uses the streams rebalance protocol, and ignores num.standby.replicas of its StreamsConfig"
for pattern in "Streams rebalance protocol enabled" "Standby replicas are configured broker-side"
do
    if ! playground container logs --container streams --no-follow --grep "$pattern" | cut -c1-300 | head -1 | grep .
    then
        logerror "❌ no log matching '$pattern' in streams"
        exit 1
    fi
done

log "👥 The group is a streams group: kafka-consumer-groups doesn't list or describe it, kafka-streams-groups does"
playground consumer-group list --type
playground streams group --application-id $APP

log "🗄️ Standby replicas of a streams group are a group config, set on the broker: streams.num.standby.replicas=1 (no group. prefix)"
configured_at=$(now)
playground streams group-config --application-id $APP --set streams.num.standby.replicas=1
log "⏳ The next assignment gives standby tasks to the members, without a restart"
wait_for_log_since "$configured_at" "standby tasks \[[0-9]" streams streams2 streams3
playground streams group --application-id $APP

log "🔫 Killing instance streams2: the broker moves its tasks to streams and streams3 after streams.session.timeout.ms (45 seconds, the minimum)"
killed_at=$(now)
playground container kill --container streams2
playground streams group --application-id $APP --wait-for-members 2 --max-wait 120
log "🧑‍🤝‍🧑 2 members left: the active tasks of streams2 moved to streams and streams3, the ones that had them as standby tasks take them over"
wait_for_log_since "$killed_at" "Assignment of" streams streams3
playground topic produce --topic streams-input --nb-messages 1000 --value "record-%g" --value-format raw
wait_for_total_count streams-output 2000

log "🔁 Restarting streams2: it joins again and gets tasks back"
restarted_at=$(now)
playground container restart --container streams2
playground streams group --application-id $APP --wait-for-members 3 --max-wait 120
wait_for_log_since "$restarted_at" "Assignment of" streams2
playground topic produce --topic streams-input --nb-messages 1000 --value "record-%g" --value-format raw
wait_for_total_count streams-output 3000

log "🌊 State of the instances and of the streams group (playground streams status)"
wait_for_streams_running $APP

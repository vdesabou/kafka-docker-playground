#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the Kafka Streams application of other/kafka-streams, scenario windowed: readings counted per sensor in tumbling
# windows of 1 minute, grace period 30 seconds, one final result per window (suppress). windowed-input has 3 partitions:
# sensor-a and sensor-b are in partition 0, sensor-c in partition 2
cd "${DIR}/../../other/kafka-streams"
DIR="$PWD"
source "${DIR}/streams-functions.bash"
start_streams_scenario windowed

# 2026-01-01T00:00:00Z: window 1 is [00:00:00, 00:01:00)
T0=1767225600000

# a reading of sensor $1 taken at T0 + $2 seconds
function produce_reading () {
    playground topic produce --topic windowed-input --nb-messages 1 --key "$1" --value "{\"ts\":$(( T0 + $2 * 1000 )),\"value\":1}" --value-format raw > /dev/null
}

log "📥 00:00:00 to 00:00:20: readings of sensor-a (0s, 10s, 20s) and sensor-b (5s, 15s), in time"
produce_reading sensor-a 0
produce_reading sensor-b 5
produce_reading sensor-a 10
produce_reading sensor-b 15
produce_reading sensor-a 20

# 💥 the gateway of sensor-b and sensor-c loses its network for two minutes: it buffers their readings
log "📡 00:00:22: the gateway of sensor-b and sensor-c loses its network, and buffers their readings"

log "📥 sensor-a, on another gateway, keeps sending: 70s, 100s, 130s"
produce_reading sensor-a 70
produce_reading sensor-a 100
produce_reading sensor-a 130

log "📡 00:02:20: the gateway is back, and sends what it buffered: sensor-b (25s, 35s, 45s) and sensor-c (25s, 35s, 45s)"
for at in 25 35 45
do
    produce_reading sensor-b $at
    produce_reading sensor-c $at
done
produce_reading sensor-c 100

wait_for_records windowed-output '(map(.key) | unique | length) >= 3' "the final counts of window 1"
sleep 5
log "📒 windowed-output: the count of each sensor for the minute 00:00"
consume_json windowed-output | jq -c 'select(.key | endswith("@2026-01-01T00:00:00Z")) | {key, value}'

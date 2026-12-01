#!/bin/bash
# a real Kafka client from this container: kafka-broker-api-versions on bootstrap server $2 (default broker:9092),
# stopped after $1 seconds (default 30). Prints its output, then "client exit code <rc>"
timeout "${1:-30}" kafka-broker-api-versions --bootstrap-server "${2:-broker:9092}" > /tmp/kafka-client.out 2>&1
rc=$?
grep -v -E "^[[:space:]]+at |SLF4J" /tmp/kafka-client.out | grep -E "broker:|Error|Exception|WARN|disconnected|Timed out|timed out|could not be established" | head -8
echo "client exit code $rc"

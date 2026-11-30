set +e
# kafka-client-metrics --list prints one subscription name per line
run_kafka_admin_tool kafka-client-metrics --list 2>/dev/null | grep -v -E "^$|SLF4J|log4j|Error|Exception" | sort
set -e

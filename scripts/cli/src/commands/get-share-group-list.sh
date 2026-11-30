set +e
run_kafka_admin_tool kafka-share-groups --list 2>/dev/null | grep -v "No configuration found" | sort
set -e

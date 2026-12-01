set +e
run_kafka_admin_tool kafka-cluster-links --list 2>/dev/null | grep -o -E "Link name: '[^']+'" | sed -E "s/Link name: '([^']+)'/\1/" | sort
set -e

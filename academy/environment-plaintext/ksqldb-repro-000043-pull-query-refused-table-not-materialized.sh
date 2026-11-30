#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# ksqlDB server and cli (same as playground run --enable-ksqldb)
export ENABLE_KSQLDB=true

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}"

log "📇 The customers, keyed by id"
for customer in c1 c2 c3
do
    playground topic produce -t customers --nb-messages 1 --key "$customer" --value "{\"name\": \"customer $customer\", \"tier\": \"gold\"}" --value-format raw > /dev/null
done

# the lookup service of the support team: the latest profile of one customer
log "The customers table, and the query of the lookup service"
playground ksqldb sql << 'EOF'
CREATE TABLE customers (id VARCHAR PRIMARY KEY, name VARCHAR, tier VARCHAR) WITH (KAFKA_TOPIC='customers', VALUE_FORMAT='JSON');
EOF

sleep 5

playground ksqldb sql << 'EOF' || true
SELECT * FROM customers WHERE id = 'c1';
EOF

#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}"

playground topic create --topic orders --nb-partitions 3

log "Small orders: fine"
playground topic produce --topic orders --nb-messages 3 --forced-value '{"order": %g, "attachment": null}'

# 💥 a new client attaches the scanned purchase order to each order: 1.5 MB per record
log "Orders with their scanned purchase order (1.5 MB each)"
playground topic produce --topic orders --nb-messages 2 --record-size 1500000 --keep-size-limits --forced-value '{"order": %g, "attachment": "scan"}' || true

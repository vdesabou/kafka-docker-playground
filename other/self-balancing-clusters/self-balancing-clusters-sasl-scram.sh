#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the scenario of self-balancing-clusters.sh on the sasl-scram environment (its KRaft controllers get the protocol and the
# credentials of the inter-broker listener from environment/sasl-scram/docker-compose-kraft.yml)
PLAYGROUND_ENVIRONMENT="sasl-scram"
source ${DIR}/self-balancing-clusters.bash

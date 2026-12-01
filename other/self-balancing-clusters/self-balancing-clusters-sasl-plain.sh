#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the scenario of self-balancing-clusters.sh on the sasl-plain environment (its KRaft controllers get the protocol and the
# credentials of the inter-broker listener from environment/sasl-plain/docker-compose-kraft.yml)
PLAYGROUND_ENVIRONMENT="sasl-plain"
source ${DIR}/self-balancing-clusters.bash

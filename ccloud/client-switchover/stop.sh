#!/bin/bash



DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# the generated gateway configuration and the file secret store (API key of the Confluent Cloud cluster)
rm -rf "${DIR}/gateway/generated"

${DIR}/../../ccloud/environment/stop.sh "${DIR}/docker-compose.plaintext.yml"

#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# PEM instead of JKS: the Kafka clients of the Connect worker read the private key and the certificates from
# PEM files (ssl.keystore.type=PEM), the broker keeps its JKS keystore. The two formats talk to each other,
# only the way each side stores its key material changes

SECURITY_DIR="${DIR}/../../environment/2way-ssl/security"

# created before the environment, so that docker does not create the mounted folder as root
mkdir -p "${DIR}/security"

playground start-environment --environment 2way-ssl --docker-compose-override-file "${PWD}/docker-compose.2way-ssl.yml"

# the worker is up, and the broker of the 2way-ssl environment requires a client certificate: the PEM keystore
# was accepted. The properties the container really uses say in which format
log "1️⃣ The Kafka clients of the worker use a PEM keystore and a PEM truststore"
playground container get-properties -c connect | grep -E "^(ssl|producer.ssl|consumer.ssl)\.(keystore|truststore)\.(type|location)" | sort
if ! playground container get-properties -c connect | grep -q "^ssl.keystore.type=PEM"
then
    logerror "❌ the worker should use ssl.keystore.type=PEM"
    exit 1
fi
log "✅ the worker joined the cluster with mTLS, with no JKS and no keystore password"

log "2️⃣ The two files of the PEM keystore, created by 'playground tools cert create' with the JKS ones"
head -1 "${SECURITY_DIR}/connect.key"
grep -m1 "BEGIN" "${SECURITY_DIR}/connect.key"
grep -m1 "BEGIN" "${SECURITY_DIR}/connect.certificate.pem"
log "They are concatenated into /tmp/kafka.connect.keystore.pem before the worker starts (docker-compose.2way-ssl.yml): a PEM keystore is one file with the private key and the certificate chain"
playground container exec --container connect --command "grep -c -- '-----BEGIN' /tmp/kafka.connect.keystore.pem"

log "3️⃣ A connector proves the producer and consumer clients of the worker authenticate with the PEM keystore"
playground topic produce -t pem-topic --nb-messages 10 << 'EOF'
{"id": %g}
EOF

playground connector create-or-update --connector filestream-sink << EOF
{
     "topics": "pem-topic",
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "file": "/tmp/pem-topic.txt"
}
EOF

MAX_WAIT=60
CUR_WAIT=0
log "⏳ Waiting up to $MAX_WAIT seconds for the 10 records to be written to /tmp/pem-topic.txt by the sink connector"
while true
do
     nb_lines=$(playground container exec --container connect --command "bash -c 'wc -l < /tmp/pem-topic.txt 2>/dev/null || echo 0'" 2>/dev/null | tr -dc '0-9')
     nb_lines=${nb_lines:-0}
     if [ "$nb_lines" -ge 10 ]
     then
          break
     fi
     CUR_WAIT=$(( CUR_WAIT+5 ))
     if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
     then
          logerror "❌ the sink connector did not write the 10 records within $MAX_WAIT seconds ($nb_lines lines)"
          playground connector diagnose --connector filestream-sink
          exit 1
     fi
     sleep 5
done
playground container exec --container connect --command "cat /tmp/pem-topic.txt"
log "✅ the consumer of the sink connector read the 10 records: mTLS with the PEM keystore works end to end"

log "4️⃣ From a JKS keystore to PEM files: 'playground tools cert convert --to pem'"
rm -f "${DIR}/security"/*.pem
playground tools cert convert --file "${SECURITY_DIR}/kafka.client.keystore.jks" --to pem --password confluent --output-folder "${DIR}/security"
playground tools cert convert --file "${SECURITY_DIR}/kafka.client.truststore.jks" --to pem --password confluent --output-folder "${DIR}/security"
ls -1 "${DIR}/security"

log "5️⃣ 'playground tools cert inspect' reads the PEM files, and checks the key against the certificate"
client_cert=$(ls "${DIR}/security"/*.certificate.pem | head -1)
client_key=$(ls "${DIR}/security"/*.key.pem | head -1)
playground tools cert inspect --file "$client_cert" --key "$client_key" --purpose client

log "6️⃣ The same certificates inline, with no file to deploy: 'playground tools cert convert --to properties'"
playground tools cert convert --file "${SECURITY_DIR}/kafka.client.keystore.jks" --to properties --password confluent --output-folder "${DIR}/security"
properties_file=$(ls "${DIR}/security"/*.properties | head -1)
grep -E "^ssl\.(keystore|truststore)\.(type|key|certificate|certificates)" "$properties_file" | cut -c1-80
log "✅ those properties are what a librdkafka client (python, go, .net) and a Kafka client with no file system need"

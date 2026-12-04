#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# Connect REST API secured twice: mTLS (listeners.https.ssl.client.auth=required) and basic authentication
# (BasicAuthSecurityRestExtension). The playground CLI sends the client certificate of the 2way-ssl environment and
# the credentials of PLAYGROUND_CONNECT_REST_BASIC_AUTH: start-environment (which waits for the REST API) and the
# connector commands below only work if both are accepted

playground start-environment --environment 2way-ssl --docker-compose-override-file "${PWD}/docker-compose.2way-ssl.yml"

SECURITY_DIR="${DIR}/../../environment/2way-ssl/security"
CA="${SECURITY_DIR}/snakeoil-ca-1.crt"
CLIENT_CERT="--cert ${SECURITY_DIR}/connect.certificate.pem --key ${SECURITY_DIR}/connect.key"

# raw curl on purpose: this is what a customer runs against the REST API, and each call below fails a different way
function rest_status () {
  # $@: extra curl options. Prints the HTTP status code, or the curl error when there is no HTTP answer
  set +e
  out=$(curl -sS --tlsv1.2 --cacert "$CA" -o /dev/null -w '%{http_code}' "$@" https://localhost:8083/connectors 2>&1)
  rc=$?
  set -e
  echo "$out"
  return $rc
}

log "1️⃣ No client certificate: the TLS handshake is refused (listeners.https.ssl.client.auth=required)"
set +e
result=$(rest_status -u admin:admin-secret)
rc=$?
set -e
echo "$result"
if [ $rc -eq 0 ] && [ "$result" == "200" ]
then
  logerror "❌ a request without a client certificate should be refused"
  exit 1
fi
log "✅ refused without a client certificate (curl exit code $rc)"

log "2️⃣ Client certificate signed by the CA, no credentials: HTTP 401"
result=$(rest_status $CLIENT_CERT)
echo "$result"
if [ "$result" != "401" ]
then
  logerror "❌ expected HTTP 401 without credentials, got $result"
  exit 1
fi
log "✅ HTTP 401 without credentials"

log "3️⃣ Client certificate, wrong password: HTTP 401"
result=$(rest_status $CLIENT_CERT -u admin:wrong-password)
echo "$result"
if [ "$result" != "401" ]
then
  logerror "❌ expected HTTP 401 with a wrong password, got $result"
  exit 1
fi
log "✅ HTTP 401 with a wrong password"

log "4️⃣ Client certificate and credentials: HTTP 200"
result=$(rest_status $CLIENT_CERT -u admin:admin-secret)
echo "$result"
if [ "$result" != "200" ]
then
  logerror "❌ expected HTTP 200 with a client certificate and credentials, got $result"
  exit 1
fi
log "✅ HTTP 200"

log "5️⃣ The playground CLI sends both (client certificate of the environment, PLAYGROUND_CONNECT_REST_BASIC_AUTH of the connect container)"
playground topic create --topic rest-demo
playground topic produce -t rest-demo --nb-messages 3 << 'EOF'
record %g
EOF

playground connector create-or-update --connector filestream-sink << EOF
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "rest-demo",
     "file": "/tmp/rest-demo.txt",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter"
}
EOF

playground connector status --connector filestream-sink

for i in $(seq 1 12)
do
  nb=$(playground container exec -c connect --command "cat /tmp/rest-demo.txt 2>/dev/null | wc -l" 2>/dev/null | tr -d ' \r' | tail -1)
  if [ "${nb:-0}" -ge 3 ]
  then
    break
  fi
  sleep 5
done
playground container exec -c connect --command "cat /tmp/rest-demo.txt"
if [ "${nb:-0}" -lt 3 ]
then
  logerror "❌ the 3 records should be in /tmp/rest-demo.txt"
  exit 1
fi
log "✅ connector created and running through the secured REST API"

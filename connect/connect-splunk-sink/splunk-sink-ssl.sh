#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.1.99"
then
     logwarn "minimal supported connector version is 2.2.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
then
     # the CFK environment mounts compose files as read-only Kubernetes Secrets: the splunk image fails to chown splunk-hec.pem
     logwarn "this test is not supported with cfk"
     exit 111
fi

log "Generating a CA, a server certificate for splunk and a truststore for connect"
mkdir -p ../../connect/connect-splunk-sink/security
cd ../../connect/connect-splunk-sink/security
playground tools cert create --output-folder "$PWD" --container connect --container splunk
# HEC serverCert: one PEM file with the server certificate, its private key and the CA (PEM blocks only, without the "Bag Attributes" lines)
sed -n '/-----BEGIN/,/-----END/p' splunk.certificate.pem splunk.key snakeoil-ca-1.crt > splunk-hec.pem
# the splunk container runs as user splunk and must read the key (test certificate only)
chmod 644 splunk-hec.pem
cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.ssl.yml"


playground container logs --container splunk --wait-for-log "Ansible playbook complete, will begin streaming splunkd_stderr.log" --max-wait 600
log "SPLUNK has started!"

log "Checking that HEC is served over HTTPS with the certificate signed by our CA"
curl -s --fail --cacert ../../connect/connect-splunk-sink/security/snakeoil-ca-1.crt https://localhost:8088/services/collector/health
echo ""


log "Splunk UI is accessible at http://127.0.0.1:8000 (admin/password)"

# log "Setting minfreemb to 1Gb (by default 5Gb)"
# playground container exec splunk bash -c 'sudo /opt/splunk/bin/splunk set minfreemb 1000 -auth "admin:password"'
# playground container exec splunk bash -c 'sudo /opt/splunk/bin/splunk restart'
# sleep 60

log "Sending messages to topic splunk-qs"
playground topic produce -t splunk-qs --nb-messages 3 << 'EOF'
{"store":{"book":[{"category":"reference", "sold": false,"author":"Nigel Rees","title":"Sayings of the Century","price":8.95},{"category":"fiction","author":"Evelyn Waugh","title":"Sword of Honour","price":12.99},{"category":"fiction","author":"J. R. R. Tolkien","title":"The Lord of the Rings","act": null, "isbn":"0-395-19395-8","price":22.99}],"bicycle":{"color":"red","price":19.95}}}
EOF

# the HEC token of default.yml
SPLUNK_HEC_TOKEN=$(awk '/^ *token:/ {print $2}' ../../connect/connect-splunk-sink/default.yml | tr -d '\r')

log "Creating Splunk sink connector (HEC over HTTPS, certificate validated with a truststore)"
playground connector create-or-update --connector splunk-sink-ssl  << EOF
{
     "connector.class": "com.splunk.kafka.connect.SplunkSinkConnector",
     "tasks.max": "1",
     "topics": "splunk-qs",
     "splunk.indexes": "main",
     "splunk.hec.uri": "https://splunk:8088",
     "splunk.hec.ssl.validate.certs": "true",
     "splunk.hec.ssl.trust.store.path": "/tmp/truststore.jks",
     "splunk.hec.ssl.trust.store.password": "confluent",
     "splunk.hec.ssl.trust.store.type": "JKS",
     "splunk.hec.token": "$SPLUNK_HEC_TOKEN",
     "splunk.sourcetypes": "my_sourcetype",
     "value.converter":"org.apache.kafka.connect.json.JsonConverter",
     "value.converter.schemas.enable":"false"
}
EOF

log "Sleeping 80 seconds"
sleep 80

log "Verify data is in splunk"
playground container exec --container splunk --command "bash -c 'sudo /opt/splunk/bin/splunk search \"source=\\\"http:splunk_hec_token\\\"\" -auth \"admin:password\"'" > /tmp/result.log  2>&1
cat /tmp/result.log
grep "Sword of Honour" /tmp/result.log

#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh
source ${DIR}/lab-utils.bash
# lab of the SASL, TLS, RBAC, OAuth, Kerberos, transactional id ACL, SCRAM mechanism and Schema Registry role binding
# exercises of https://kafka-docker-playground.io/#/academy (the 🔐 Platform, Security & Cloud Infra support area): runs
# their reproduction models and asserts the symptom each exercise is about, then the fix the page gives. Each model
# starts its own environment (sasl-plain, 2way-ssl, rbac-sasl-plain, sasl-oauthbearer, kerberos, ldap-authorizer-sasl-plain,
# sasl-scram). The 🌊 Streams, SR & Non-Java exercises are in academy-areas.sh
lab_require_plaintext
academy="${DIR}/../../academy"

function run_model () {
    lab_run bash -c "cd '$academy/$1' && bash '$2'"
}

log "Exercise: SASL, the sink connector is refused after a password rotation"
run_model environment-sasl-plain sasl-plain-repro-000028-sink-fails-authentication-old-password.sh
lab_expect_contains "SaslAuthenticationException: Authentication failed: Invalid username or password"
lab_expect_contains "🔑 SASL authentication refused with the connector's own credentials: consumer.override.sasl.jaas.config"
playground connector create-or-update --connector filestream-sink << 'EOF'
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "payments",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "consumer.override.sasl.jaas.config": "org.apache.kafka.common.security.plain.PlainLoginModule required username=\"client\" password=\"client-secret\";"
}
EOF
sleep 10
lab_run playground container exec -c connect --command "cat /tmp/output.json"
lab_expect_contains '{"payment": 5}'

log "Exercise: TLS, the connector fails when it uses the IP address of the broker"
run_model environment-2way-ssl 2way-ssl-repro-000029-sink-fails-tls-broker-by-ip-address.sh
lab_expect_contains "No subject alternative names matching IP address"
lab_expect_contains "🔐 TLS handshake refused (No subject alternative names matching IP address"
broker_ip=$(playground --output-level ERROR container exec -c connect --command "getent hosts broker" | awk '{print $1}' | tail -1)
lab_run playground tools cert inspect --server broker:9092 --hostname "$broker_ip" --output-dir /tmp
lab_expect_contains "regenerate with -ext SAN=ip:$broker_ip (an address only matches an IP entry, never a DNS one)"
playground connector create-or-update --connector filestream-sink << 'EOF'
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "payments",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "consumer.override.bootstrap.servers": "broker:9092"
}
EOF
sleep 10
lab_run playground container exec -c connect --command "cat /tmp/output.json"
lab_expect_contains '{"payment": 3}'

log "Exercise: TLS, the Connect worker does not come back after a hardware swap (its clock behind)"
run_model environment-2way-ssl 2way-ssl-repro-000037-connect-worker-down-clock-behind-certificate-not-yet-valid.sh
lab_expect_contains "runs with the fake clock"
lab_expect_contains "the connect REST API does not answer, is the worker up?"
lab_run playground container logs -c connect --errors
lab_expect_contains "CertificateNotYetValidException: NotBefore:"
lab_run playground debug clock -c connect
lab_expect_contains "offset -17"
lab_run playground debug clock -c connect --reset
lab_expect_contains "no fake clock"
MAX_WAIT=120
CUR_WAIT=0
until playground --output-level ERROR connector status --connector filestream-sink 2>&1 | grep -q "✅ RUNNING  0:🟢 RUNNING"
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
    then
        logerror "❌ filestream-sink is not RUNNING $MAX_WAIT seconds after the clock reset"
        exit 1
    fi
done
lab_run playground topic produce -t payments --nb-messages 2 --forced-value '{"payment": %g, "after": "reset"}'
sleep 10
lab_run playground container exec -c connect --command "cat /tmp/output.json"
lab_expect_contains '{"payment": 2, "after": "reset"}'

log "Exercise: RBAC, the connector runs as its own service account"
run_model environment-rbac-sasl-plain rbac-repro-000031-sink-not-authorized-own-service-account.sh
lab_expect_contains "TopicAuthorizationException: Not authorized to access topics: [invoices]"
lab_run playground connector diagnose --connector invoices-sink
# (the name of the principal comes from the example run with playground run, appSA for a learner; the lab runs the models
# with bash, so it is <principal> here)
lab_expect_contains "(principal.service.name) is not authorized on Topic:invoices"
lab_expect_contains "--role DeveloperRead --resource Topic:invoices"
lab_run playground rbac role-binding create --principal User:appSA --role DeveloperRead --resource Topic:invoices
lab_run playground connector restart --connector invoices-sink
sleep 15
lab_run playground connector status --connector invoices-sink
lab_expect_contains "GroupAuthorizationException: Not authorized to access group: connect-invoices-sink"
lab_run playground rbac role-binding create --principal User:appSA --role DeveloperRead --resource Group:connect-invoices-sink
lab_run playground connector restart --connector invoices-sink
sleep 15
lab_run playground container exec -c connect --command "cat /tmp/output.json"
lab_expect_contains '{"invoice": 5}'

log "Exercise: OAuth, the connector cannot get its token after a secret rotation"
run_model environment-sasl-oauthbearer oauth-repro-000032-sink-cannot-get-token-rotated-secret.sh
lab_expect_contains "was encountered reading the token endpoint response"
lab_run playground connector diagnose --connector shipments-sink
lab_expect_contains "🎟️ the token endpoint refused the OAuth client of the connector"
playground connector create-or-update --connector shipments-sink << 'EOF'
{
     "tasks.max": "1",
     "connector.class": "org.apache.kafka.connect.file.FileStreamSinkConnector",
     "topics": "shipments",
     "file": "/tmp/output.json",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "consumer.override.sasl.jaas.config": "org.apache.kafka.common.security.oauthbearer.OAuthBearerLoginModule required clientId=\"client\" clientSecret=\"client-secret\";"
}
EOF
sleep 10
lab_run playground container exec -c connect --command "cat /tmp/output.json"
lab_expect_contains '{"shipment": 5}'

log "Exercise: Kerberos, the connector fails after a restart, Checksum failed"
run_model environment-kerberos kerberos-repro-000033-sink-fails-after-key-rotation-old-keytab.sh
lab_expect_contains "LoginException: Checksum failed"
lab_run playground connector diagnose --connector orders-sink
lab_expect_contains "🎫 Kerberos login refused (Checksum failed) with consumer.override.sasl.jaas.config"
lab_run playground container exec -c kdc --command "kadmin.local -q 'ktadd -k /var/lib/secret/orders-sink.key -norandkey orders_sink@TEST.CONFLUENT.IO' && chmod a+r /var/lib/secret/orders-sink.key"
lab_run playground connector restart --connector orders-sink
sleep 15
lab_run playground container exec -c connect --command "cat /tmp/output.json"
lab_expect_contains '{"order": 3, "day": "tuesday"}'

log "Exercise: ACLs, the exactly-once source connector cannot use its transactional id"
run_model environment-ldap-authorizer-sasl-plain ldap-authorizer-repro-000042-exactly-once-source-transactional-id-not-authorized.sh
lab_expect_contains "TransactionalIdAuthorizationException: Transactional Id authorization failed."
lab_run playground connector diagnose --connector events-source
# the principal comes from the example that was run (playground run), the lab runs the model with bash
lab_expect_contains "--operation WRITE --operation DESCRIBE --resource TransactionalId:connect-cluster-events-source --prefix"
lab_run playground rbac acl create --principal User:charlie --operation WRITE --operation DESCRIBE --resource TransactionalId:connect-cluster-events-source --prefix
lab_run playground connector restart --connector events-source
lab_run playground topic consume --topic events --min-expected-messages 5 --timeout 60
lab_expect_contains "event 5"
lab_run playground broker transactions list
lab_expect_contains "connect-cluster-events-source-0"

log "Exercise: SCRAM, the new user of the connector is refused (a credential of another mechanism)"
run_model environment-sasl-scram sasl-scram-repro-000044-sink-refused-scram-credential-of-another-mechanism.sh
lab_expect_contains "invalid credentials with SASL mechanism SCRAM-SHA-256"
lab_run playground connector diagnose --connector filestream-sink
lab_expect_contains "🧂 SCRAM: the brokers keep one credential per user and mechanism, and the client logged in with SCRAM-SHA-256"
lab_run playground broker scram list --user payments-app
lab_expect_contains "payments-app  SCRAM-SHA-512 (iterations 8192)"
lab_run playground broker scram set --user payments-app --mechanism SCRAM-SHA-256 --password payments-app-secret
lab_expect_contains "SCRAM-SHA-256 (iterations 8192), SCRAM-SHA-512 (iterations 8192)"
lab_run playground connector restart --connector filestream-sink
sleep 15
lab_run playground container exec -c connect --command "cat /tmp/output.json"
lab_expect_contains '{"payment": 3}'

log "Exercise: RBAC, the Avro sink connector is denied, on this server (no role binding on the subject)"
run_model environment-rbac-sasl-plain rbac-repro-000048-sink-denied-on-subject-schema-registry.sh
lab_expect_contains "User is denied operation on this server.; error code: 40301"
lab_run playground connector diagnose --connector invoices-sink
lab_expect_contains "needs DeveloperRead on the subject of the records, invoices-value with TopicNameStrategy"
lab_run playground rbac role-binding create --principal User:appSA --role DeveloperRead --resource Subject:invoices-value
lab_run playground connector restart --connector invoices-sink
MAX_WAIT=120
CUR_WAIT=0
until playground --output-level ERROR container exec -c connect --command "cat /tmp/output.json" 2>/dev/null | grep -q "Struct{id=5"
do
    sleep 5
    CUR_WAIT=$(( CUR_WAIT+5 ))
    if [[ "$CUR_WAIT" -gt "$MAX_WAIT" ]]
    then
        logerror "❌ the invoices are not written $MAX_WAIT seconds after the role binding on the subject"
        exit 1
    fi
done
log "✅ the 5 invoices are written"
log "✅ academy security lab (🔐 Platform, Security & Cloud Infra): the exercises behave as the page says"

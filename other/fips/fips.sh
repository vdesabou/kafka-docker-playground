#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# "FIPS 140-3 is supported starting with Confluent Platform 8.2", and enable.fips.mode exists since 8.2
if ! version_gt $TAG_BASE "8.1.99"
then
  logwarn "FIPS 140-3 mode (enable.fips.mode) needs Confluent Platform 8.2 or later"
  exit 111
fi

# the example brings its own TLS environment (2way-ssl, with docker-compose.2way-ssl.yml on top)
if [ -n "$PLAYGROUND_ENVIRONMENT" ] && [ "$PLAYGROUND_ENVIRONMENT" != "plaintext" ] && [ "$PLAYGROUND_ENVIRONMENT" != "2way-ssl" ]
then
  logwarn "this example only runs on the 2way-ssl environment (not $PLAYGROUND_ENVIRONMENT)"
  exit 111
fi

# Brokers and KRaft controllers in FIPS 140-3 mode: enable.fips, the Bouncy Castle FIPS providers, BCFKS keystores,
# TLSv1.3 / TLSv1.2 only, FIPS cipher suites only, and every listener in SSL (the CONTROLLER listener included).
# Schema Registry and Connect are untouched: "Any cipher suites for TLS connections from ksqlDB, Connect, Confluent
# Control Center, or Schema Registry to a broker are enforced by the broker"
playground start-environment --environment 2way-ssl --docker-compose-override-file "${PWD}/docker-compose.2way-ssl.yml"

log "🔐 FIPS configuration of the broker"
playground container get-properties -c broker | grep -E "^(enable\.fips(\.mode)?|security\.providers|ssl\.(enabled\.protocols|cipher\.suites|keystore\.type|truststore\.type|keymanager\.algorithm|trustmanager\.algorithm)|listener\.security\.protocol\.map)=" | tee /tmp/fips-broker-properties.txt
for expected in "enable.fips=true" "enable.fips.mode=fips-140-3" "ssl.keystore.type=BCFKS" "listener.security.protocol.map=SSL:SSL,CONTROLLER:SSL"
do
  if ! grep -q -x -F "$expected" /tmp/fips-broker-properties.txt
  then
    logerror "❌ the broker should have $expected"
    exit 1
  fi
done
for container in controller broker
do
  line=$(playground container logs -c $container --grep "FIPS mode enabled: true" --no-follow 2>&1 | grep "FIPS mode enabled: true" | tail -1)
  if [ -z "$line" ]
  then
    logerror "❌ $container should log 'FIPS mode enabled: true'"
    exit 1
  fi
  echo "$line"
done
log "✅ the broker and the controller started in FIPS 140-3 mode (the docs: with a non-compliant configuration, Confluent Platform will not start)"

# a TLS handshake with the broker from the connect container (openssl, with the client certificate of the
# environment: ssl.client.auth=required). No playground command opens a raw TLS session with a given suite / version.
# --root: client.key is mode 600 and owned by the host user (playground tools cert create), so appuser can't read it on
# Linux (docker or podman); Docker Desktop on a Mac hides the ownership
function tls_handshake () {
  playground container exec -c connect --root --command "openssl s_client -connect broker:9092 -brief -CAfile /etc/kafka/secrets/snakeoil-ca-1.crt -cert /etc/kafka/secrets/client.certificate.pem -key /etc/kafka/secrets/client.key $* < /dev/null 2>&1" 2>&1
}

function expect_handshake_accepted () {
  set +e
  out=$(tls_handshake "$@")
  rc=$?
  set -e
  if [ $rc -ne 0 ] || ! echo "$out" | grep -q "CONNECTION ESTABLISHED"
  then
    echo "$out"
    logerror "❌ the broker should accept a TLS handshake with: $*"
    exit 1
  fi
  log "✅ accepted ($*): $(echo "$out" | grep -E "Protocol version|Ciphersuite" | tr '\n' ' ')"
}

function expect_handshake_refused () {
  set +e
  out=$(tls_handshake "$@")
  rc=$?
  set -e
  if [ $rc -eq 0 ] || echo "$out" | grep -q "CONNECTION ESTABLISHED"
  then
    echo "$out"
    logerror "❌ the broker should refuse a TLS handshake with: $*"
    exit 1
  fi
  log "✅ refused ($*): $(echo "$out" | grep -m1 -o -E "[a-z0-9 ]*alert [a-z ]*|no protocols available|no ciphers available" | head -1)"
}

log "1️⃣ TLS handshakes with the broker (openssl s_client)"
expect_handshake_accepted -tls1_3 -ciphersuites TLS_AES_128_GCM_SHA256
expect_handshake_accepted -tls1_2 -cipher ECDHE-RSA-AES256-GCM-SHA384
# ChaCha20-Poly1305 is not a FIPS-approved algorithm
expect_handshake_refused -tls1_3 -ciphersuites TLS_CHACHA20_POLY1305_SHA256
expect_handshake_refused -tls1_2 -cipher ECDHE-RSA-CHACHA20-POLY1305
# TLSv1.1: only TLSv1.2 and TLSv1.3 are allowed (SECLEVEL=0, otherwise OpenSSL refuses TLSv1.1 itself)
expect_handshake_refused -tls1_1 -cipher "DEFAULT@SECLEVEL=0"

log "2️⃣ Kafka clients: the console producer / consumer of the playground (Java client, default JSSE provider)"
playground topic create --topic fips-orders

log "A client with the default TLS settings (the broker only offers TLSv1.3 / TLSv1.2 with the FIPS suites above)"
playground topic produce --topic fips-orders --nb-messages 10 --forced-value '{"id": %g, "client": "default"}'

log "A client restricted to TLSv1.2 and TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384 (FIPS approved)"
playground topic produce --topic fips-orders --nb-messages 10 --forced-value '{"id": %g, "client": "tls12-aes-gcm"}' \
  --producer-property ssl.enabled.protocols=TLSv1.2 --producer-property ssl.cipher.suites=TLS_ECDHE_RSA_WITH_AES_256_GCM_SHA384

log "A client restricted to TLS_CHACHA20_POLY1305_SHA256 (not FIPS approved): the broker refuses the handshake"
set +e
playground topic produce --topic fips-orders --nb-messages 1 --forced-value '{"id": %g, "client": "chacha20"}' \
  --producer-property ssl.enabled.protocols=TLSv1.3 --producer-property ssl.cipher.suites=TLS_CHACHA20_POLY1305_SHA256 \
  --producer-property max.block.ms=20000 --producer-property delivery.timeout.ms=20000 --producer-property request.timeout.ms=10000 > /tmp/fips-chacha20.log 2>&1
rc=$?
set -e
if [ $rc -eq 0 ] || ! grep -q -E "SslAuthenticationException|SSL handshake failed" /tmp/fips-chacha20.log
then
  cat /tmp/fips-chacha20.log
  logerror "❌ the producer restricted to TLS_CHACHA20_POLY1305_SHA256 should fail with SslAuthenticationException"
  exit 1
fi
log "✅ refused: $(grep -m1 -o -E "SslAuthenticationException.*|SSL handshake failed.*" /tmp/fips-chacha20.log | cut -c1-200)"
grep -m1 -E "SSLHandshakeException|Received fatal alert" /tmp/fips-chacha20.log || true

log "3️⃣ The 20 accepted records are in the topic, the refused one is not"
playground topic consume --topic fips-orders --min-expected-messages 20 --timeout 60 > /tmp/fips-consume.log 2>&1 || { cat /tmp/fips-consume.log; logerror "❌ 20 records expected in fips-orders"; exit 1; }
nb_default=$(grep -c '"client": *"default"' /tmp/fips-consume.log || true)
nb_tls12=$(grep -c '"client": *"tls12-aes-gcm"' /tmp/fips-consume.log || true)
nb_chacha=$(grep -c '"client": *"chacha20"' /tmp/fips-consume.log || true)
if [ "$nb_default" -ne 10 ] || [ "$nb_tls12" -ne 10 ] || [ "$nb_chacha" -ne 0 ]
then
  cat /tmp/fips-consume.log
  logerror "❌ expected 10 default, 10 tls12-aes-gcm and 0 chacha20 records, got $nb_default, $nb_tls12 and $nb_chacha"
  exit 1
fi
log "✅ 10 records from the default client, 10 from the TLSv1.2 AES-GCM client, none from the ChaCha20 client"

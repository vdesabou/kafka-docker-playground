#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

# Rotating the certificate of a broker WITHOUT restarting it, and what an expired certificate looks like.
# The keystore of the SSL listener is a per-broker dynamic config: changing it reloads the keystore in place.
# The broker validates a keystore before accepting it (a real handshake), so it also refuses an expired one
# with the exact error a client would raise.

SECURITY_DIR="${DIR}/../../environment/2way-ssl/security"

# created before the environment, so that docker does not create the mounted folder as root
mkdir -p "${DIR}/security"

playground start-environment --environment 2way-ssl --docker-compose-override-file "${PWD}/docker-compose.2way-ssl.yml"

# the CA of the environment is created by its start: the certificates of this example are created after it
function create_broker_cert () {
  name="$1"
  not_before="$2"
  not_after="$3"
  log "🔐 broker certificate $name, valid $not_before → $not_after, signed by the CA of the environment"
  docker run --quiet --rm -u0 -v "${SECURITY_DIR}:/ca:ro" -v "${DIR}/security:/out" \
    -v "${DIR}/create-broker-cert.bash:/create-broker-cert.bash:ro" "${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG}" \
    bash -c 'bash /create-broker-cert.bash "$1" "$2" "$3" && chown -R "$4" /out' _ "$name" "$not_before" "$not_after" "$(id -u):$(id -g)" > /tmp/certificate-expiry-rotation-cert.log 2>&1 \
    || { cat /tmp/certificate-expiry-rotation-cert.log; logerror "❌ could not create the broker certificate $name"; exit 1; }
}

# the keystore the broker serves on its SSL listener, replaced live with 'playground broker config set'.
# ssl.keystore.* are per-broker dynamic configs: --broker 1, not cluster wide. Returns the exit code and
# leaves the output of the last config set in /tmp/certificate-expiry-rotation-set.log
function set_broker_keystore () {
  keystore="$1"
  playground broker config set --broker 1 --key listener.name.ssl.ssl.keystore.type --value PKCS12 > /tmp/certificate-expiry-rotation-set.log 2>&1 || return 1
  playground broker config set --broker 1 --key listener.name.ssl.ssl.keystore.location --value "/etc/kafka/app-secrets/${keystore}" > /tmp/certificate-expiry-rotation-set.log 2>&1 || return 1
  playground broker config set --broker 1 --key listener.name.ssl.ssl.keystore.password --value confluent > /tmp/certificate-expiry-rotation-set.log 2>&1 || return 1
  playground broker config set --broker 1 --key listener.name.ssl.ssl.key.password --value confluent > /tmp/certificate-expiry-rotation-set.log 2>&1 || return 1
}

function produce_one_record () {
  playground topic produce -t expiry-topic --nb-messages 1 > /tmp/certificate-expiry-rotation-produce.log 2>&1 << 'PRODUCE'
{"id": %g}
PRODUCE
}

# openssl validity dates (UTC)
NOT_BEFORE="$(date -u -v-3d +%Y%m%d%H%M%SZ 2>/dev/null || date -u -d '3 days ago' +%Y%m%d%H%M%SZ)"
NOT_AFTER_EXPIRED="$(date -u -v-1d +%Y%m%d%H%M%SZ 2>/dev/null || date -u -d '1 day ago' +%Y%m%d%H%M%SZ)"
NOT_AFTER_RENEWED="$(date -u -v+10y +%Y%m%d%H%M%SZ 2>/dev/null || date -u -d '10 years' +%Y%m%d%H%M%SZ)"

log "1️⃣ Rotating the broker certificate live: a renewed keystore, installed without a restart"
create_broker_cert "renewed" "$NOT_BEFORE" "$NOT_AFTER_RENEWED"
if ! set_broker_keystore "kafka.broker-renewed.keystore.jks"
then
    cat /tmp/certificate-expiry-rotation-set.log
    logerror "❌ the broker should accept the renewed (valid) certificate"
    exit 1
fi
log "The broker reloaded its keystore in place: clients still work, nothing was restarted"
if ! produce_one_record
then
    cat /tmp/certificate-expiry-rotation-produce.log
    logerror "❌ producing should work after the live rotation"
    exit 1
fi
log "✅ a record was produced through the SSL listener after the live rotation, with no broker restart"

log "2️⃣ The broker refuses to serve an EXPIRED certificate, with the exact error a client raises"
create_broker_cert "expired" "$NOT_BEFORE" "$NOT_AFTER_EXPIRED"
# this install is expected to fail: the broker validates the keystore with a real handshake before accepting it
set +e
set_broker_keystore "kafka.broker-expired.keystore.jks"
set_rc=$?
set -e
if [ $set_rc -eq 0 ]
then
    logerror "❌ the broker should have refused the expired certificate"
    exit 1
fi
grep -E "certificate_expired|CertificateExpiredException|PKIX path validation failed|validity check failed" /tmp/certificate-expiry-rotation-set.log | head -3
if ! grep -q "certificate_expired\|CertificateExpiredException\|PKIX path validation failed\|validity check failed" /tmp/certificate-expiry-rotation-set.log
then
    logerror "❌ the failure should name the expired certificate, see /tmp/certificate-expiry-rotation-set.log"
    tail -40 /tmp/certificate-expiry-rotation-set.log
    exit 1
fi
log "✅ the broker rejected the expired certificate (certificate_expired / PKIX path validation failed): that is also what a client sees on expiry day"

log "3️⃣ The broker kept serving the renewed certificate: the failed install changed nothing"
if ! produce_one_record
then
    cat /tmp/certificate-expiry-rotation-produce.log
    logerror "❌ producing should still work: the rejected install must not have replaced the renewed certificate"
    exit 1
fi
log "✅ still producing: a rejected rotation leaves the previous (valid) certificate in place"

log "4️⃣ 'playground tools cert inspect' flags an expiring or expired certificate before the clients break"
playground tools cert inspect --file "${DIR}/security/kafka.broker-expired.keystore.jks" --password confluent --purpose server --output-dir /tmp/playground-cert-inspect || true

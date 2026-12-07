#!/bin/bash
# run by certificate-expiry-rotation.sh in the connect image, like 'playground tools cert create':
#   /ca  = environment/2way-ssl/security (the CA of the environment, read only)
#   /out = other/certificate-expiry-rotation/security
# creates /out/kafka.broker-<name>.keystore.jks (password confluent): a broker key pair, with the subject
# alternative names the environment uses, signed by the CA of the environment.
#   $1 name
#   $2 not_before (openssl date, e.g. 20261201000000Z)
#   $3 not_after  (openssl date): a past $3 makes an already-expired certificate
set -e
set -o pipefail

name="$1"
not_before="$2"
not_after="$3"
maybe_provider=""
if openssl version | grep -q "OpenSSL 3"
then
    maybe_provider="-provider base"
fi

keystore="/out/kafka.broker-${name}.keystore.jks"
rm -f "$keystore" "/out/broker-${name}.csr" "/out/broker-${name}-ca1-signed.crt"

# the same SANs as the certificate the 2way-ssl environment generates for the broker: a dynamic keystore update
# is refused if the SANs do not match the ones currently served (InvalidRequestException: SubjectAltNames do not match)
keytool -genkey -noprompt -alias broker -dname "CN=broker,OU=TEST,O=CONFLUENT,L=PaloAlto,S=Ca,C=US" \
    -ext "SAN=dns:broker,dns:broker.kerberos-demo.local,dns:localhost" -keystore "$keystore" \
    -keyalg RSA -keysize 2048 -storepass confluent -keypass confluent -storetype pkcs12
keytool -keystore "$keystore" -alias broker -certreq -file "/out/broker-${name}.csr" \
    -storepass confluent -keypass confluent -ext "SAN=dns:broker,dns:broker.kerberos-demo.local,dns:localhost"

cat << EOF > /tmp/extfile
[req]
distinguished_name = req_distinguished_name
x509_extensions = v3_req
prompt = no
[req_distinguished_name]
CN = broker
[v3_req]
subjectAltName = @alt_names
[alt_names]
DNS.1 = broker
DNS.2 = localhost
DNS.3 = broker.kerberos-demo.local
EOF

# the CA key stays in /ca: openssl writes its serial file next to the certificate it signs. -not_before / -not_after
# set the validity window explicitly (OpenSSL 1.1.1+), so a window entirely in the past yields an expired certificate
openssl x509 -req -CA /ca/snakeoil-ca-1.crt -CAkey /ca/snakeoil-ca-1.key -in "/out/broker-${name}.csr" \
    -out "/out/broker-${name}-ca1-signed.crt" -not_before "$not_before" -not_after "$not_after" \
    -CAcreateserial -CAserial /out/ca.srl -passin pass:confluent -extensions v3_req -extfile /tmp/extfile $maybe_provider
keytool -noprompt -keystore "$keystore" -alias CARoot -import -file /ca/snakeoil-ca-1.crt \
    -storepass confluent -keypass confluent
keytool -noprompt -keystore "$keystore" -alias broker -import -file "/out/broker-${name}-ca1-signed.crt" \
    -storepass confluent -keypass confluent -ext "SAN=dns:broker,dns:broker.kerberos-demo.local,dns:localhost"
rm -f "/out/broker-${name}.csr" /out/ca.srl

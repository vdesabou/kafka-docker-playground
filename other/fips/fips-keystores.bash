#!/bin/bash
# Run by the fips-keystores service of docker-compose.2way-ssl.yml, in the connect image (keytool, openssl and the
# Bouncy Castle FIPS jar of Confluent Platform), before the brokers and the controllers start.
#
# FIPS: "Cryptographic materials, such as keys and the keystore, must be password-encrypted and use the BCFKS (Bouncy
# Castle FIPS KeyStore) format". The 2way-ssl environment creates PKCS12 keystores (playground tools cert create, run by
# its start.sh, in /etc/kafka/secrets): they are converted to BCFKS in /etc/kafka/fips (a volume shared with the brokers
# and the controllers). The controllers have no certificate in the environment (their listener is PLAINTEXT there):
# they get one, signed by the CA of the environment, for their SSL listener.
set -e

src=/etc/kafka/secrets
out=/etc/kafka/fips
bc_jar=$(ls /usr/share/java/kafka/bc-fips-*.jar | head -1)
bc=(-providerclass org.bouncycastle.jcajce.provider.BouncyCastleFipsProvider -providerpath "$bc_jar")

rm -rf "${out:?}"/*
echo "confluent" > "$out/password"

# PKCS12 → BCFKS (the command of the docs, Configure keystores)
for name in broker broker2 broker3 client
do
    [ -f "$src/kafka.$name.keystore.jks" ] || continue
    keytool -importkeystore -noprompt -srckeystore "$src/kafka.$name.keystore.jks" -srcstoretype PKCS12 -srcstorepass confluent \
        -destkeystore "$out/kafka.$name.keystore.bcfks" -deststoretype BCFKS -deststorepass confluent -destkeypass confluent "${bc[@]}"
done

# controllers: a BCFKS keystore created directly (keytool -storetype BCFKS), its certificate signed by the CA
for name in controller controller2 controller3
do
    keystore="$out/kafka.$name.keystore.bcfks"
    keytool -genkeypair -noprompt -alias "$name" -dname "CN=$name,OU=TEST,O=CONFLUENT,L=PaloAlto,S=Ca,C=US" \
        -ext "SAN=dns:$name,dns:localhost" -keyalg RSA -keysize 2048 -validity 9999 \
        -keystore "$keystore" -storetype BCFKS -storepass confluent -keypass confluent "${bc[@]}"
    keytool -certreq -alias "$name" -file "/tmp/$name.csr" -keystore "$keystore" -storetype BCFKS -storepass confluent "${bc[@]}"
    printf 'subjectAltName=DNS:%s,DNS:localhost\n' "$name" > "/tmp/$name.ext"
    openssl x509 -req -in "/tmp/$name.csr" -CA "$src/snakeoil-ca-1.crt" -CAkey "$src/snakeoil-ca-1.key" -passin pass:confluent \
        -CAcreateserial -CAserial "/tmp/ca.srl" -out "/tmp/$name.crt" -days 9999 -sha256 -extfile "/tmp/$name.ext"
    keytool -importcert -noprompt -alias CARoot -file "$src/snakeoil-ca-1.crt" -keystore "$keystore" -storetype BCFKS -storepass confluent "${bc[@]}"
    keytool -importcert -noprompt -alias "$name" -file "/tmp/$name.crt" -keystore "$keystore" -storetype BCFKS -storepass confluent "${bc[@]}"
done

# one truststore for all: the CA of the environment
keytool -importcert -noprompt -alias CARoot -file "$src/snakeoil-ca-1.crt" -keystore "$out/truststore.bcfks" -storetype BCFKS -storepass confluent "${bc[@]}"

# the brokers and the controllers run as appuser
chmod 644 "$out"/*
ls -l "$out"

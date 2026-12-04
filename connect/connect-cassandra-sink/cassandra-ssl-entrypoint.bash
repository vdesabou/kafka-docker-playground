#!/bin/bash
# Entrypoint of the cassandra container in cassandra-sink-ssl.sh: turns on password authentication, authorization and
# client to node TLS in cassandra.yaml, then starts Cassandra with the entrypoint of the image.
set -e
CONF=/etc/cassandra/cassandra.yaml
sed -i 's/^authenticator: AllowAllAuthenticator/authenticator: PasswordAuthenticator/' "$CONF"
sed -i 's/^authorizer: AllowAllAuthorizer/authorizer: CassandraAuthorizer/' "$CONF"
# client_encryption_options: TLS required (optional: false), server certificate and key in the keystore created by
# playground tools cert create
sed -i '/^client_encryption_options:/,/^[a-z]/ {
  s/^    enabled: false/    enabled: true/
  s#^    keystore: conf/.keystore#    keystore: /etc/cassandra/secrets/kafka.cassandra.keystore.jks#
  s/^    keystore_password: cassandra/    keystore_password: confluent/
}' "$CONF"
grep -E '^authenticator|^authorizer' "$CONF"
sed -n '/^client_encryption_options:/,/keystore_password/p' "$CONF"
exec docker-entrypoint.sh cassandra -f

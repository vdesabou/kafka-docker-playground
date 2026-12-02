#!/bin/bash
# Based on https://github.com/ist-dsi/docker-kerberos/blob/master/kdc-kadmin/init-script.sh
# by Simão Martins and David Duarte, as used by connect/connect-sftp-source.
#
# On top of the realm, this one creates the two principals the example needs and exports their keytabs
# to a volume shared with the database and Connect containers:
#   <SERVICE_NAME>/<SERVICE_HOSTNAME>@REALM  the database service principal, in <SERVICE_NAME>.keytab
#                                            (oracle: read by SQLNET.KERBEROS5_KEYTAB,
#                                             postgres: read by krb_server_keyfile)
#   connectuser@REALM                        the client the JDBC connector authenticates as
#   <SERVICE_NAME>/<host>@REALM              for each host of SERVICE_EXTRA_HOSTNAMES (space separated, optional),
#                                            in <SERVICE_NAME>.keytab too: a client that canonicalizes the host
#                                            name with a reverse DNS lookup gets the short name on podman
# Also used by connect/connect-jdbc-postgresql-source and connect/connect-jdbc-postgresql-sink.
set -e

REALM="${REALM:-EXAMPLE.COM}"
ORACLE_HOSTNAME="${ORACLE_HOSTNAME:-oracle.kerberos-demo.local}"
SERVICE_NAME="${SERVICE_NAME:-oracle}"
SERVICE_HOSTNAME="${SERVICE_HOSTNAME:-$ORACLE_HOSTNAME}"
CLIENT_PRINCIPAL="${CLIENT_PRINCIPAL:-connectuser}"
SERVICE_EXTRA_HOSTNAMES="${SERVICE_EXTRA_HOSTNAMES:-}"
SHARED="${SHARED:-/shared}"
KADMIN_PRINCIPAL_FULL=$KADMIN_PRINCIPAL@$REALM
KDC_KADMIN_SERVER=$(hostname -f)

mkdir -p "$SHARED"

tee /etc/krb5.conf <<EOF
[libdefaults]
	default_realm = $REALM
	dns_lookup_kdc = no
	dns_lookup_realm = no
	rdns = false
	forwardable = true

[realms]
	$REALM = {
		kdc_ports = 88,750
		kadmind_port = 749
		kdc = $KDC_KADMIN_SERVER
		admin_server = $KDC_KADMIN_SERVER
	}

[domain_realm]
	.kerberos-demo.local = $REALM
	kerberos-demo.local = $REALM
EOF

tee /etc/krb5kdc/kdc.conf <<EOF
[realms]
	$REALM = {
		acl_file = /etc/krb5kdc/kadm5.acl
		max_renewable_life = 7d 0h 0m 0s
		supported_enctypes = $SUPPORTED_ENCRYPTION_TYPES
		default_principal_flags = +preauth
	}
EOF

tee /etc/krb5kdc/kadm5.acl <<EOF
$KADMIN_PRINCIPAL_FULL *
EOF

echo "=== creating the realm $REALM ==="
MASTER_PASSWORD=$(tr -cd '[:alnum:]' < /dev/urandom | fold -w30 | head -n1)
krb5_newrealm <<EOF
$MASTER_PASSWORD
$MASTER_PASSWORD
EOF

kadmin.local -q "delete_principal -force $KADMIN_PRINCIPAL_FULL"
kadmin.local -q "addprinc -pw $KADMIN_PASSWORD $KADMIN_PRINCIPAL_FULL"

echo "=== creating the ${SERVICE_NAME} service principal and the client principal ==="
# -randkey: the keytab is the only credential, nobody types a password
kadmin.local -q "addprinc -randkey ${SERVICE_NAME}/${SERVICE_HOSTNAME}@${REALM}"
kadmin.local -q "addprinc -randkey ${CLIENT_PRINCIPAL}@${REALM}"

rm -f "${SHARED}/${SERVICE_NAME}.keytab" "${SHARED}/${CLIENT_PRINCIPAL}.keytab"
kadmin.local -q "ktadd -k ${SHARED}/${SERVICE_NAME}.keytab ${SERVICE_NAME}/${SERVICE_HOSTNAME}@${REALM}"
kadmin.local -q "ktadd -k ${SHARED}/${CLIENT_PRINCIPAL}.keytab ${CLIENT_PRINCIPAL}@${REALM}"
for extra_hostname in ${SERVICE_EXTRA_HOSTNAMES}
do
  kadmin.local -q "addprinc -randkey ${SERVICE_NAME}/${extra_hostname}@${REALM}"
  kadmin.local -q "ktadd -k ${SHARED}/${SERVICE_NAME}.keytab ${SERVICE_NAME}/${extra_hostname}@${REALM}"
done

# the database and Connect containers do not run as root
chmod 644 "${SHARED}/${SERVICE_NAME}.keytab" "${SHARED}/${CLIENT_PRINCIPAL}.keytab"
cp /etc/krb5.conf "${SHARED}/krb5.conf"
chmod 644 "${SHARED}/krb5.conf"

echo "=== keytabs ==="
klist -ke "${SHARED}/${SERVICE_NAME}.keytab"
klist -ke "${SHARED}/${CLIENT_PRINCIPAL}.keytab"

touch "${SHARED}/.ready"
echo "✅ KDC ready for realm ${REALM}"

krb5kdc
kadmind -nofork

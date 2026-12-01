#!/bin/bash
set -e

REALM="${REALM:-KDEMO.LOCAL}"
NETBIOS="${NETBIOS:-KDEMO}"
BASE_DN="${BASE_DN:-DC=kdemo,DC=local}"
DC_HOST="${DC_HOST:-dc.kdemo.local}"
BIND_USER="${BIND_USER:-sqluser}"
BIND_PASSWORD="${BIND_PASSWORD:-Password123!}"
CHECK_ACCOUNT="${CHECK_ACCOUNT:-connectuser}"

log() { echo "[sqlserver-ad] $*"; }

log "waiting for the Active Directory domain to be provisioned"
until [ -f /shared/.ready ]
do
    sleep 5
done

log "installing the SQL Server service keytab"
mkdir -p /var/opt/mssql/secrets
cp /shared/mssql.keytab /var/opt/mssql/secrets/mssql.keytab
chown mssql:root /var/opt/mssql/secrets/mssql.keytab
chmod 440 /var/opt/mssql/secrets/mssql.keytab
chown -R mssql:root /var/opt/mssql 2>/dev/null || true

# /etc/krb5.keytab is what marks the host as joined to the domain
if [ -f /shared/host.keytab ]
then
    log "installing the host keytab as /etc/krb5.keytab"
    cp /shared/host.keytab /etc/krb5.keytab
    chmod 600 /etc/krb5.keytab
    klist -k /etc/krb5.keytab 2>&1 | head -5 || true
fi

# SQL Server asks NSS for the account exactly as it is written in CREATE LOGIN, so the SSSD domain is
# named after the NetBIOS name and the names are rendered as DOMAIN\user. SSSD reads the directory with a
# simple bind as the privileged account (the domain controller is configured to accept it), which keeps
# this to one moving part instead of a machine account and a host keytab.
# The placeholders are substituted below: a quoted heredoc keeps the %, $ and \ of the SSSD syntax intact.
log "writing /etc/sssd/sssd.conf"
cat > /etc/sssd/sssd.conf << 'SSSDCONF'
[sssd]
config_file_version = 2
domains = @NETBIOS@
services = nss, pam, ifp

[nss]
filter_users = root,mssql

[pam]

[domain/@NETBIOS@]
id_provider = ldap
auth_provider = krb5
ldap_schema = ad
ldap_uri = ldap://@DC_HOST@
ldap_search_base = @BASE_DN@
ldap_default_bind_dn = CN=@BIND_USER@,CN=Users,@BASE_DN@
ldap_default_authtok = @BIND_PASSWORD@
ldap_id_mapping = True
ldap_referrals = False
krb5_realm = @REALM@
krb5_server = @DC_HOST@
enumerate = False
cache_credentials = False
fallback_homedir = /home/%u
default_shell = /bin/bash
use_fully_qualified_names = True
full_name_format = %2$s\%1$s
re_expression = (((?P<domain>[^\\]+)\\(?P<name>.+$))|((?P<name>[^@]+)@(?P<domain>.+$))|(^(?P<name>[^@\\]+)$))
SSSDCONF

sed -i "s|@NETBIOS@|${NETBIOS}|g; s|@DC_HOST@|${DC_HOST}|g; s|@BASE_DN@|${BASE_DN}|g; \
        s|@BIND_USER@|${BIND_USER}|g; s|@BIND_PASSWORD@|${BIND_PASSWORD}|g; s|@REALM@|${REALM}|g" \
    /etc/sssd/sssd.conf
chmod 600 /etc/sssd/sssd.conf

# the InfoPipe responder SQL Server queries for the account SID talks over the system bus, which a
# container does not have by default
log "starting the system bus"
mkdir -p /run/dbus
rm -f /run/dbus/pid
dbus-daemon --system --fork

log "starting sssd"
rm -rf /var/lib/sss/db/* 2>/dev/null || true
/usr/sbin/sssd -D -f 2>/dev/null &

# SQL Server only resolves an Active Directory login once NSS answers for it in the DOMAIN\user form
for _ in $(seq 1 40)
do
    if getent passwd "${NETBIOS}\\${CHECK_ACCOUNT}" > /dev/null 2>&1
    then
        log "✅ NSS resolves the Active Directory account: $(getent passwd "${NETBIOS}\\${CHECK_ACCOUNT}")"
        log "   SID: $(sssctl user-checks "${NETBIOS}\\${CHECK_ACCOUNT}" 2>&1 | grep -iE 'sid|InfoPipe' | head -2 | tr '\n' ' ')"
        break
    fi
    sleep 2
done

if ! getent passwd "${NETBIOS}\\${CHECK_ACCOUNT}" > /dev/null 2>&1
then
    log "⚠️ NSS cannot resolve ${NETBIOS}\\${CHECK_ACCOUNT}, CREATE LOGIN FROM WINDOWS will fail"
    log "   short name lookup: $(getent passwd "${CHECK_ACCOUNT}" || echo 'also fails')"
fi

log "starting SQL Server"
exec su -s /bin/bash -c /opt/mssql/bin/sqlservr mssql

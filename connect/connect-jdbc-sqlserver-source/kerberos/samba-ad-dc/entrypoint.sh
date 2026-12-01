#!/bin/bash
set -e

REALM="${REALM:-KDEMO.LOCAL}"
DOMAIN="${DOMAIN:-KDEMO}"
DNS_ZONE="$(echo "$REALM" | tr '[:upper:]' '[:lower:]')"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-Password123!}"
DC_IP="${DC_IP:-10.177.0.10}"
SQLSERVER_IP="${SQLSERVER_IP:-10.177.0.11}"
SQLSERVER_HOST="${SQLSERVER_HOST:-sqlserver}"
SHARED="${SHARED:-/shared}"
BIND_USER_NAME="${BIND_USER_NAME:-sqluser}"

log() { echo "[samba-ad-dc] $*"; }

# the samba ldb modules are in a multiarch directory; without LDB_MODULES_PATH the provisioning fails
# with "Module [samba_secrets] not found - do you need to set LDB_MODULES_PATH?"
# (samba-dsdb-modules installs them; with --no-install-recommends alone they are missing)
for d in /usr/lib/*-linux-gnu/samba/ldb /usr/lib/*-linux-gnu/ldb/modules/ldb
do
    if [ -f "$d/samba_secrets.so" ]
    then
        export LDB_MODULES_PATH="$d"
        break
    fi
done
log "LDB_MODULES_PATH=${LDB_MODULES_PATH:-<not set, using the samba default>}"

mkdir -p "$SHARED"

if [ ! -f /var/lib/samba/private/sam.ldb ]
then
    log "provisioning the Active Directory domain $REALM"
    rm -f /etc/samba/smb.conf
    samba-tool domain provision \
        --use-rfc2307 \
        --realm="$REALM" \
        --domain="$DOMAIN" \
        --server-role=dc \
        --dns-backend=SAMBA_INTERNAL \
        --adminpass="$ADMIN_PASSWORD" \
        --host-ip="$DC_IP" \
        --option="dns forwarder = 127.0.0.11" \
        --option="posix:eadb = /var/lib/samba/private/eadb.tdb"
    cp -f /var/lib/samba/private/krb5.conf /etc/krb5.conf

    # the container filesystem has no extended attribute support (Docker on macOS), so the NT ACLs of
    # sysvol are stored in a tdb instead: without it, provisioning dies in setsysvolacl / set_nt_acl
    # SSSD in the SQL Server container reads the directory with a simple bind over plain LDAP
    if ! grep -q "ldap server require strong auth" /etc/samba/smb.conf
    then
        sed -i "s|^\[global\]|[global]\n\tldap server require strong auth = no|" /etc/samba/smb.conf
    fi

    if ! grep -q "posix:eadb" /etc/samba/smb.conf
    then
        sed -i "s|^\[global\]|[global]\n\tposix:eadb = /var/lib/samba/private/eadb.tdb|" /etc/samba/smb.conf
    fi

    # 🔑 the SQL Server service account and its SPNs. SQL Server authenticates clients with the
    # keytab of these SPNs, and queries Active Directory with this same account.
    log "creating the SQL Server service account and its SPNs"
    samba-tool user create sqluser "$ADMIN_PASSWORD"
    samba-tool spn add "MSSQLSvc/${SQLSERVER_HOST}.${DNS_ZONE}:1433" sqluser
    samba-tool spn add "MSSQLSvc/${SQLSERVER_HOST}.${DNS_ZONE}" sqluser

    # the Kafka Connect client principal
    log "creating the Kafka Connect client account"
    samba-tool user create connectuser "$ADMIN_PASSWORD"

    # a machine account for the SQL Server host: /etc/krb5.keytab is what marks a Linux host as joined
    # to the domain, and SSSD uses it to bind to the directory
    log "creating the computer account of the SQL Server host"
    samba-tool computer create "${SQLSERVER_HOST}" 2>/dev/null || true
    samba-tool spn add "host/${SQLSERVER_HOST}.${DNS_ZONE}" "${SQLSERVER_HOST}\$" 2>/dev/null || true

    log "exporting the keytabs to $SHARED"
    rm -f "$SHARED/mssql.keytab" "$SHARED/connectuser.keytab"
    samba-tool domain exportkeytab "$SHARED/mssql.keytab" --principal=sqluser
    samba-tool domain exportkeytab "$SHARED/mssql.keytab" --principal="MSSQLSvc/${SQLSERVER_HOST}.${DNS_ZONE}:1433"
    samba-tool domain exportkeytab "$SHARED/mssql.keytab" --principal="MSSQLSvc/${SQLSERVER_HOST}.${DNS_ZONE}"
    samba-tool domain exportkeytab "$SHARED/connectuser.keytab" --principal=connectuser
    rm -f "$SHARED/host.keytab"
    samba-tool domain exportkeytab "$SHARED/host.keytab" --principal="${SQLSERVER_HOST}\$" 2>/dev/null || true
    samba-tool domain exportkeytab "$SHARED/host.keytab" --principal="host/${SQLSERVER_HOST}.${DNS_ZONE}" 2>/dev/null || true
    # samba exports the MSSQLSvc entries with arcfour-hmac only, which modern Kerberos rejects: copy the
    # AES keys of the account under the SPN names so SQL Server has a usable key for its own service
    log "adding AES entries for the MSSQLSvc SPNs"
    /add-aes-spn-entries.py "$SHARED/mssql.keytab" "$BIND_USER_NAME" \
        "MSSQLSvc/${SQLSERVER_HOST}.${DNS_ZONE}:1433" "MSSQLSvc/${SQLSERVER_HOST}.${DNS_ZONE}"

    # the SQL Server process does not run as root in its container, and neither does Connect
    chmod 644 "$SHARED/mssql.keytab" "$SHARED/connectuser.keytab" "$SHARED/host.keytab" 2>/dev/null || true
else
    log "domain already provisioned, starting"
fi

log "starting samba"
samba -D

# the DNS records of the zone are served by samba itself, so they can only be added once it runs
for _ in $(seq 1 60)
do
    if samba-tool dns query 127.0.0.1 "$DNS_ZONE" @ SOA -U "Administrator%${ADMIN_PASSWORD}" > /dev/null 2>&1
    then
        break
    fi
    sleep 2
done

if ! samba-tool dns query 127.0.0.1 "$DNS_ZONE" "$SQLSERVER_HOST" A -U "Administrator%${ADMIN_PASSWORD}" > /dev/null 2>&1
then
    log "adding the A record ${SQLSERVER_HOST}.${DNS_ZONE} -> ${SQLSERVER_IP}"
    samba-tool dns add 127.0.0.1 "$DNS_ZONE" "$SQLSERVER_HOST" A "$SQLSERVER_IP" -U "Administrator%${ADMIN_PASSWORD}"
fi

log "✅ domain $REALM ready"
touch "$SHARED/.ready"

# keep the container in the foreground, following the samba log
tail -f /dev/null

FROM ubuntu:22.04

# A Samba Active Directory domain controller: KDC, LDAP and DNS in one container.
# SQL Server on Linux cannot use a plain MIT KDC: it resolves the Kerberos principal of a login
# through Active Directory (LDAP), with the account of network.privilegedadaccount.
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
         samba samba-dsdb-modules samba-vfs-modules smbclient krb5-user winbind \
         dnsutils ca-certificates \
    && rm -rf /var/lib/apt/lists/* \
    && rm -f /etc/samba/smb.conf

COPY entrypoint.sh /entrypoint.sh
COPY add-aes-spn-entries.py /add-aes-spn-entries.py
RUN chmod +x /entrypoint.sh /add-aes-spn-entries.py

EXPOSE 53/tcp 53/udp 88/tcp 88/udp 389/tcp 636/tcp
ENTRYPOINT ["/entrypoint.sh"]

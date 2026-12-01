FROM mcr.microsoft.com/mssql/server:2019-latest

# SQL Server resolves Active Directory accounts to SIDs through SSSD and NSS, not through its own LDAP
# client: "SSSD must be configured and running for SQL Server to create Active Directory logins
# successfully"
# (https://learn.microsoft.com/en-us/sql/linux/sql-server-linux-active-directory-join-domain).
# Without it, CREATE LOGIN ... FROM WINDOWS fails with "Msg 15401 Windows NT user or group not found"
# and SQL Server never even opens an LDAP connection.
USER root

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
         sssd sssd-tools sssd-ldap sssd-dbus libnss-sss libpam-sss adcli krb5-user ldap-utils \
         dbus \
         libsasl2-modules-gssapi-mit \
    && rm -rf /var/lib/apt/lists/*

# NSS must ask SSSD for users and groups
RUN sed -i 's/^passwd:.*/passwd:         files sss/; s/^group:.*/group:          files sss/; s/^shadow:.*/shadow:         files sss/' /etc/nsswitch.conf

COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh

ENTRYPOINT ["/entrypoint.sh"]

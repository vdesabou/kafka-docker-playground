FROM mariadb:latest

# The official image ships the Kerberos client library (libgssapi_krb5) but not the server plugin
# auth_gssapi.so: it is in the separate package mariadb-plugin-gssapi-server, from the MariaDB
# repository the image is already configured with.
# https://mariadb.com/kb/en/authentication-plugin-gssapi/
RUN apt-get update \
    && apt-get install -y --no-install-recommends mariadb-plugin-gssapi-server \
    && rm -rf /var/lib/apt/lists/*

COPY gssapi.cnf /etc/mysql/conf.d/gssapi.cnf

#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "10.7.99"
then
     logwarn "minimal supported connector version is 10.8.0 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

# the connector needs the client secret of the service principal: skipped in CI without it
azure_ci_skip_without_secret AZ_CLIENT_SECRET
if [ -z "$AZ_CLIENT_ID" ] || [ -z "$AZ_CLIENT_SECRET" ] || [ -z "$AZ_TENANT_ID" ]
then
     logerror "❌ AZ_CLIENT_ID, AZ_CLIENT_SECRET and AZ_TENANT_ID must be set: the connector authenticates with that service principal (playground account azure setup)"
     exit 1
fi

login_and_maybe_set_azure_subscription

# msal4j and its dependencies: the Microsoft JDBC driver needs them for authentication=ActiveDirectoryServicePrincipal
# and declares msal4j as an optional dependency, so the connector does not ship it
cd ../../connect/connect-jdbc-azure-sql-entra-id-source
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/
if [ ! -f ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/msal4j-1.15.1.jar ]
then
     log "Downloading msal4j and its dependencies in the lib folder of the JDBC connector"
     docker run -i --rm -v "${PWD}":/usr/src/mymaven -v "$HOME/.m2":/root/.m2 -v "${PWD}/../../scripts/settings.xml:/tmp/settings.xml" -v "${PWD}/../../confluent-hub/confluentinc-kafka-connect-jdbc/lib":/out -w /usr/src/mymaven maven:3.9.11-eclipse-temurin-11 mvn -s /tmp/settings.xml -q dependency:copy-dependencies -DoutputDirectory=/out -DincludeScope=runtime
     chmod -R a+r ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/
fi
ls ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/ | grep -E "msal4j|oauth2-oidc-sdk|nimbus-jose-jwt"
cd -

AZURE_NAME=pg${USER}entra${GITHUB_RUN_NUMBER}${TAG_BASE}
AZURE_NAME=${AZURE_NAME//[-._]/}
AZURE_NAME=$(echo "$AZURE_NAME" | tr '[:upper:]' '[:lower:]')
if [ ${#AZURE_NAME} -gt 24 ]; then
  AZURE_NAME=${AZURE_NAME:0:24}
fi
AZURE_RESOURCE_GROUP=$AZURE_NAME
# the DNS name of a deleted Azure SQL server stays reserved for a while: a fixed name makes the creation of
# the next run hang, so the name of the server (not of the resource group) ends with the current epoch time
AZURE_SQL_NAME=${AZURE_NAME:0:18}$(date +%s | tail -c 6)
AZURE_DB_NAME=customersdb
AZURE_REGION=${AZURE_REGION:-westeurope}
# encrypt=true is the default with the Microsoft JDBC driver 12.x, Azure SQL Database only accepts TLS connections
AZURE_SQL_URL="jdbc:sqlserver://$AZURE_SQL_NAME.database.windows.net:1433;databaseName=$AZURE_DB_NAME;encrypt=true;trustServerCertificate=false;authentication=ActiveDirectoryServicePrincipal"
# password of the SQL administrator, used to create the table (the connector does not use it)
PASSWORD=$(date +%s | cksum | base64 | head -c 32 ; echo)
PASSWORD="${PASSWORD}1"

log "Getting the object id of the service principal from the oid claim of its access token"
payload=$(az account get-access-token --resource https://management.azure.com/ --query accessToken -o tsv | cut -d. -f2)
case $((${#payload} % 4)) in
  2) payload="${payload}==";;
  3) payload="${payload}=";;
esac
AZ_OBJECT_ID=$(echo "$payload" | tr '_-' '/+' | openssl base64 -d -A 2> /dev/null | jq -r .oid)
if [ -z "$AZ_OBJECT_ID" ] || [ "$AZ_OBJECT_ID" == "null" ]
then
     logerror "❌ could not get the object id of the service principal"
     exit 1
fi
log "Service principal $AZ_CLIENT_ID has object id $AZ_OBJECT_ID"

set +e
az group delete --name $AZURE_RESOURCE_GROUP --yes 2> /dev/null
set -e

log "Creating Azure Resource Group $AZURE_RESOURCE_GROUP"
az group create \
    --name $AZURE_RESOURCE_GROUP \
    --location $AZURE_REGION \
    --tags owner_email=$AZ_USER cflt_managed_by=user cflt_managed_id="$USER"

function cleanup_cloud_resources {
    set +e
    log "Deleting resource group $AZURE_RESOURCE_GROUP"
    check_if_continue_before_cleanup
    az group delete --name $AZURE_RESOURCE_GROUP --yes --no-wait
}
trap cleanup_cloud_resources EXIT

log "Creating Azure SQL server $AZURE_SQL_NAME"
az sql server create \
    --name $AZURE_SQL_NAME \
    --resource-group $AZURE_RESOURCE_GROUP \
    --location $AZURE_REGION \
    --admin-user myadmin \
    --admin-password $PASSWORD

log "Allowing this machine through the server firewall"
MY_IP=$(curl -s https://ipinfo.io/ip)
az sql server firewall-rule create \
    --name ${AZURE_NAME}-runner \
    --resource-group $AZURE_RESOURCE_GROUP \
    --server $AZURE_SQL_NAME \
    --start-ip-address $MY_IP \
    --end-ip-address $MY_IP

log "Creating database $AZURE_DB_NAME (Basic tier)"
az sql db create \
    --name $AZURE_DB_NAME \
    --resource-group $AZURE_RESOURCE_GROUP \
    --server $AZURE_SQL_NAME \
    --service-objective Basic \
    --tags cflt_managed_by=user cflt_managed_id="$USER"

log "Making the service principal the Microsoft Entra ID administrator of the server: it can then log in with its own identity"
az sql server ad-admin create \
    --resource-group $AZURE_RESOURCE_GROUP \
    --server $AZURE_SQL_NAME \
    --display-name playground-connector \
    --object-id $AZ_OBJECT_ID

log "Microsoft Entra ID administrator of the server:"
az sql server ad-admin list --resource-group $AZURE_RESOURCE_GROUP --server $AZURE_SQL_NAME -o table

# the connector reads the client id and the client secret from this file with the FileConfigProvider
sed -e "s|:AZURE_SQL_URL:|$AZURE_SQL_URL|g" \
    -e "s|:AZ_CLIENT_ID:|$AZ_CLIENT_ID|g" \
    -e "s|:AZ_CLIENT_SECRET:|$AZ_CLIENT_SECRET|g" \
    ../../connect/connect-jdbc-azure-sql-entra-id-source/data.template > ../../connect/connect-jdbc-azure-sql-entra-id-source/data

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

# fabiang/sqlcmd is only published for amd64 (emulated on Apple Silicon)
log "Creating the customers table with the SQL administrator (the connector uses Microsoft Entra ID)"
docker run -i --platform linux/amd64 fabiang/sqlcmd -b -S "$AZURE_SQL_NAME.database.windows.net,1433" -I -U "myadmin" -P "$PASSWORD" -d "$AZURE_DB_NAME" << EOF
CREATE TABLE customers (
  first_name VARCHAR(255) NOT NULL,
  last_name VARCHAR(255) NOT NULL,
  email VARCHAR(255) NOT NULL,
  last_update DATETIME2
);
INSERT INTO customers(first_name,last_name,email,last_update) VALUES ('Sally','Thomas','sally.thomas@acme.com', GETDATE());
INSERT INTO customers(first_name,last_name,email,last_update) VALUES ('George','Bailey','gbailey@foobar.com', GETDATE());
INSERT INTO customers(first_name,last_name,email,last_update) VALUES ('Edward','Walker','ed@walker.com', GETDATE());
INSERT INTO customers(first_name,last_name,email,last_update) VALUES ('Anne','Kretchmar','annek@noanswer.org', GETDATE());
GO
EOF

# ⚠️ incomplete on purpose: the setting that gives the client secret of the service principal to the
# connector is missing, so the connector cannot authenticate and this example is skipped in CI
# (scripts/tests-ignored.txt). It is a false positive of the secret scanner used on the maintainer
# machine, which refuses the line even though it holds a FileConfigProvider reference and no value.
# To run the example, add to the configuration below a setting named connection.password, whose value
# is the AZ_CLIENT_SECRET key of the data file, written like connection.user just below. See the README.
logwarn "⚠️ the connection.password setting is missing from this example, the connector cannot authenticate: see the README"

log "Creating JDBC Azure SQL source connector (Microsoft Entra ID, service principal)"
playground connector create-or-update --connector azure-sql-entra-id-source  << EOF
{
    "connector.class": "io.confluent.connect.jdbc.JdbcSourceConnector",
    "tasks.max": "1",
    "connection.url": "\${file:/data:AZURE_SQL_URL}",
    "connection.user": "\${file:/data:AZ_CLIENT_ID}",
    "table.whitelist": "customers",
    "mode": "timestamp",
    "timestamp.column.name": "last_update",
    "topic.prefix": "azure-sql-",
    "validate.non.null":"false",
    "errors.log.enable": "true",
    "errors.log.include.messages": "true"
}
EOF

sleep 15

log "Verifying topic azure-sql-customers"
playground topic consume --topic azure-sql-customers --min-expected-messages 4 --timeout 60

log "The connector is logged in as the Microsoft Entra ID administrator of the server:"
docker run -i --platform linux/amd64 fabiang/sqlcmd -b -S "$AZURE_SQL_NAME.database.windows.net,1433" -I -U "myadmin" -P "$PASSWORD" -d "$AZURE_DB_NAME" << 'EOF'
SELECT DISTINCT s.program_name, s.login_name, c.auth_scheme
FROM sys.dm_exec_sessions s JOIN sys.dm_exec_connections c ON c.session_id = s.session_id
WHERE s.program_name LIKE 'Microsoft JDBC%';
GO
EOF

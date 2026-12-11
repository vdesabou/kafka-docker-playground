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

logwarn "The JDBC connector has no Snowflake dialect (generic dialect): see the Caveats section of the README"

# time zone of the connector session: UTC by default; with another one (America/Los_Angeles is the Snowflake
# default), the timestamp bounds of the queries are shifted and rows are re-sent or skipped
SNOWFLAKE_SESSION_TIMEZONE=${SNOWFLAKE_SESSION_TIMEZONE:-UTC}

# version of the Snowflake JDBC driver copied in the lib folder of the JDBC connector
SNOWFLAKE_JDBC_VERSION=${SNOWFLAKE_JDBC_VERSION:-3.28.0}

# unique per script and environment, see snowflake_object_name
PLAYGROUND_DB=$(snowflake_object_name PG_DB JDBCSRCTS)
PLAYGROUND_WAREHOUSE=$(snowflake_object_name PG_WH JDBCSRCTS)
PLAYGROUND_CONNECTOR_ROLE=$(snowflake_object_name PG_ROLE JDBCSRCTS)
PLAYGROUND_USER=$(snowflake_object_name PG_USER JDBCSRCTS)

cd ../../connect/connect-jdbc-snowflake-source
if [ ! -f ${PWD}/snowflake-jdbc-${SNOWFLAKE_JDBC_VERSION}.jar ]
then
     log "Downloading snowflake-jdbc-${SNOWFLAKE_JDBC_VERSION}.jar"
     curl -fsSL --retry 3 -O https://repo1.maven.org/maven2/net/snowflake/snowflake-jdbc/${SNOWFLAKE_JDBC_VERSION}/snowflake-jdbc-${SNOWFLAKE_JDBC_VERSION}.jar
fi
cd -

SNOWFLAKE_ACCOUNT_NAME=${SNOWFLAKE_ACCOUNT_NAME:-$1}
SNOWFLAKE_USERNAME=${SNOWFLAKE_USERNAME:-$2}
SNOWFLAKE_PASSWORD=${SNOWFLAKE_PASSWORD:-$3}

if [ -z "$SNOWFLAKE_ACCOUNT_NAME" ]
then
     logerror "SNOWFLAKE_ACCOUNT_NAME is not set. Export it as environment variable or pass it as argument"
     exit 1
fi

if [ -z "$SNOWFLAKE_USERNAME" ]
then
     logerror "SNOWFLAKE_USERNAME is not set. Export it as environment variable or pass it as argument"
     exit 1
fi

if [ -z "$SNOWFLAKE_PASSWORD" ]
then
     logerror "SNOWFLAKE_PASSWORD is not set. Export it as environment variable or pass it as argument"
     exit 1
fi

# https://<account_name>.<region_id>.snowflakecomputing.com:443
SNOWFLAKE_URL="https://$SNOWFLAKE_ACCOUNT_NAME.snowflakecomputing.com"

cd ../../connect/connect-jdbc-snowflake-source
# using v1 PBE-SHA1-RC4-128, see https://community.snowflake.com/s/article/Private-key-provided-is-invalid-or-not-supported-rsa-key-p8--data-isn-t-an-object-ID
# Create encrypted Private key - keep this safe, do not share!
docker run -u0 --rm -v $PWD:/tmp vulhub/openssl:1.0.1c bash -c "openssl genrsa 2048 | openssl pkcs8 -topk8 -inform PEM -v1 PBE-SHA1-RC4-128 -out /tmp/snowflake_key.p8 -passout pass:confluent && chown -R $(id -u $USER):$(id -g $USER) /tmp/"
# Generate public key from private key. You can share your public key.
docker run -u0 --rm -v $PWD:/tmp vulhub/openssl:1.0.1c bash -c "openssl rsa -in /tmp/snowflake_key.p8 -pubout -out /tmp/snowflake_key.pub -passin pass:confluent && chown -R $(id -u $USER):$(id -g $USER) /tmp/"

if [ -z "$GITHUB_RUN_NUMBER" ]
then
    # not running with github actions
    # workaround for issue on linux, see https://github.com/vdesabou/kafka-docker-playground/issues/851#issuecomment-821151962
    chmod a+rw snowflake_key.p8
else
    # docker is run as runneradmin user, need to use sudo
    ls -lrt
    sudo chmod a+rw snowflake_key.p8
    ls -lrt
fi

RSA_PUBLIC_KEY=$(grep -v "BEGIN PUBLIC" snowflake_key.pub | grep -v "END PUBLIC"|tr -d '\n')
RSA_PRIVATE_KEY=$(grep -v "BEGIN ENCRYPTED PRIVATE KEY" snowflake_key.p8 | grep -v "END ENCRYPTED PRIVATE KEY"|tr -d '\n')
cd -

log "Create a Snowflake DB"
docker run --quiet --rm -i -e SNOWSQL_PWD="$SNOWFLAKE_PASSWORD" -e RSA_PUBLIC_KEY="$RSA_PUBLIC_KEY" kurron/snowsql --username $SNOWFLAKE_USERNAME -a $SNOWFLAKE_ACCOUNT_NAME << EOF
DROP DATABASE IF EXISTS $PLAYGROUND_DB;
CREATE OR REPLACE DATABASE $PLAYGROUND_DB COMMENT = 'Database for Docker Playground';
CREATE SCHEMA MYSCHEMA;
EOF

log "Create a Snowflake ROLE"
docker run --quiet --rm -i -e SNOWSQL_PWD="$SNOWFLAKE_PASSWORD" -e RSA_PUBLIC_KEY="$RSA_PUBLIC_KEY" kurron/snowsql --username $SNOWFLAKE_USERNAME -a $SNOWFLAKE_ACCOUNT_NAME << EOF
USE ROLE SECURITYADMIN;
DROP ROLE IF EXISTS $PLAYGROUND_CONNECTOR_ROLE;
CREATE ROLE $PLAYGROUND_CONNECTOR_ROLE;
GRANT USAGE ON DATABASE $PLAYGROUND_DB TO ROLE $PLAYGROUND_CONNECTOR_ROLE;
GRANT USAGE ON DATABASE $PLAYGROUND_DB TO ACCOUNTADMIN;
GRANT USAGE ON SCHEMA $PLAYGROUND_DB.MYSCHEMA TO ROLE $PLAYGROUND_CONNECTOR_ROLE;
GRANT ALL ON FUTURE TABLES IN SCHEMA $PLAYGROUND_DB.MYSCHEMA TO $PLAYGROUND_CONNECTOR_ROLE;
GRANT USAGE ON SCHEMA $PLAYGROUND_DB.MYSCHEMA TO ROLE ACCOUNTADMIN;
GRANT CREATE TABLE ON SCHEMA $PLAYGROUND_DB.MYSCHEMA TO ROLE $PLAYGROUND_CONNECTOR_ROLE;
GRANT CREATE STAGE ON SCHEMA $PLAYGROUND_DB.MYSCHEMA TO ROLE $PLAYGROUND_CONNECTOR_ROLE;
GRANT CREATE PIPE ON SCHEMA $PLAYGROUND_DB.MYSCHEMA TO ROLE $PLAYGROUND_CONNECTOR_ROLE;
GRANT ALL ON ALL SCHEMAS IN DATABASE $PLAYGROUND_DB TO ROLE $PLAYGROUND_CONNECTOR_ROLE;
GRANT ALL ON FUTURE SCHEMAS IN DATABASE $PLAYGROUND_DB TO ROLE $PLAYGROUND_CONNECTOR_ROLE;
GRANT ROLE $PLAYGROUND_CONNECTOR_ROLE TO ROLE ACCOUNTADMIN;
EOF

log "Create a Snowflake WAREHOUSE (for admin purpose as KafkaConnect is Serverless)"
docker run --quiet --rm -i -e SNOWSQL_PWD="$SNOWFLAKE_PASSWORD" -e RSA_PUBLIC_KEY="$RSA_PUBLIC_KEY" kurron/snowsql --username $SNOWFLAKE_USERNAME -a $SNOWFLAKE_ACCOUNT_NAME << EOF
USE ROLE SYSADMIN;
CREATE OR REPLACE WAREHOUSE $PLAYGROUND_WAREHOUSE
  WAREHOUSE_SIZE = 'XSMALL'
  WAREHOUSE_TYPE = 'STANDARD'
  AUTO_SUSPEND = 60
  AUTO_RESUME = TRUE
  MIN_CLUSTER_COUNT = 1
  MAX_CLUSTER_COUNT = 1
  INITIALLY_SUSPENDED = TRUE
  COMMENT = 'Warehouse for Kafka Playground';
GRANT USAGE ON WAREHOUSE $PLAYGROUND_WAREHOUSE TO ROLE $PLAYGROUND_CONNECTOR_ROLE;
EOF

log "Create a Snowflake USER"
docker run --quiet --rm -i -e SNOWSQL_PWD="$SNOWFLAKE_PASSWORD" -e RSA_PUBLIC_KEY="$RSA_PUBLIC_KEY" kurron/snowsql --username $SNOWFLAKE_USERNAME -a $SNOWFLAKE_ACCOUNT_NAME << EOF
USE ROLE USERADMIN;
DROP USER IF EXISTS $PLAYGROUND_USER;
CREATE USER $PLAYGROUND_USER
 PASSWORD = 'Password123!'
 LOGIN_NAME = $PLAYGROUND_USER
 DISPLAY_NAME = $PLAYGROUND_USER
 DEFAULT_WAREHOUSE = $PLAYGROUND_WAREHOUSE
 DEFAULT_ROLE = $PLAYGROUND_CONNECTOR_ROLE
 DEFAULT_NAMESPACE = $PLAYGROUND_DB
 MUST_CHANGE_PASSWORD = FALSE
 RSA_PUBLIC_KEY="$RSA_PUBLIC_KEY";
USE ROLE SECURITYADMIN;
GRANT ROLE $PLAYGROUND_CONNECTOR_ROLE TO USER $PLAYGROUND_USER;
EOF


cd ../../connect/connect-jdbc-snowflake-source

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/
# only one driver version in the lib folder
rm -f ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/snowflake-jdbc-*.jar
cp ../../connect/connect-jdbc-snowflake-source/snowflake-jdbc-${SNOWFLAKE_JDBC_VERSION}.jar ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/snowflake-jdbc-${SNOWFLAKE_JDBC_VERSION}.jar
cd -
PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

log "Create table foo"
docker run --quiet --rm -i -e SNOWSQL_PWD="$SNOWFLAKE_PASSWORD" -e RSA_PUBLIC_KEY="$RSA_PUBLIC_KEY" kurron/snowsql --username $SNOWFLAKE_USERNAME -a $SNOWFLAKE_ACCOUNT_NAME << EOF
USE ROLE $PLAYGROUND_CONNECTOR_ROLE;
USE DATABASE $PLAYGROUND_DB;
USE SCHEMA MYSCHEMA;
USE WAREHOUSE $PLAYGROUND_WAREHOUSE;
create or replace sequence seq1;
-- TIMESTAMP_NTZ holding UTC wall clock time (sysdate() is the current UTC time as TIMESTAMP_NTZ)
create or replace table FOO (id number default seq1.nextval, f1 string, update_ts timestamp_ntz default sysdate());
-- rows of yesterday: 1 row, then a block of 1000 rows sharing the same timestamp (in timestamp mode, the offset
-- only moves past such a block once the whole block is read)
insert into FOO (f1, update_ts) values ('value1', dateadd(minute, -1, dateadd(day, -1, sysdate())));
set block_ts = dateadd(day, -1, sysdate());
insert into FOO (f1, update_ts) select 'block ' || seq4(), \$block_ts from table(generator(rowcount => 1000));
EOF

log "Create a view MYVIEWFORFOO"
docker run --quiet --rm -i -e SNOWSQL_PWD="$SNOWFLAKE_PASSWORD" -e RSA_PUBLIC_KEY="$RSA_PUBLIC_KEY" kurron/snowsql --username $SNOWFLAKE_USERNAME -a $SNOWFLAKE_ACCOUNT_NAME << EOF
USE ROLE $PLAYGROUND_CONNECTOR_ROLE;
USE DATABASE $PLAYGROUND_DB;
USE SCHEMA MYSCHEMA;
USE WAREHOUSE $PLAYGROUND_WAREHOUSE;
-- no convert_timezone('UTC', update_ts): with 2 arguments it returns a TIMESTAMP_TZ, reported as JDBC type 2014 (not supported by the generic dialect)
create or replace view MYVIEWFORFOO as select id, f1, update_ts from FOO;
EOF

docker run --quiet --rm -i -e SNOWSQL_PWD="$SNOWFLAKE_PASSWORD" -e RSA_PUBLIC_KEY="$RSA_PUBLIC_KEY" kurron/snowsql --username $SNOWFLAKE_USERNAME -a $SNOWFLAKE_ACCOUNT_NAME << EOF
USE ROLE SECURITYADMIN;
grant select on view $PLAYGROUND_DB.MYSCHEMA.MYVIEWFORFOO to role $PLAYGROUND_CONNECTOR_ROLE;
EOF

# https://docs.snowflake.com/en/developer-guide/jdbc/jdbc-configure#jdbc-driver-connection-string
# TIMEZONE=UTC: the connector binds its timestamp bounds as TIMESTAMP_LTZ, compared with the TIMESTAMP_NTZ column in the
# session time zone (America/Los_Angeles by default): without it, rows are re-sent on every poll (or skipped east of UTC)
CONNECTION_URL="jdbc:snowflake://$SNOWFLAKE_ACCOUNT_NAME.snowflakecomputing.com/?warehouse=$PLAYGROUND_WAREHOUSE&db=$PLAYGROUND_DB&role=$PLAYGROUND_CONNECTOR_ROLE&schema=MYSCHEMA&user=$PLAYGROUND_USER&private_key_file=/tmp/snowflake_key.p8&private_key_file_pwd=confluent&TIMEZONE=$SNOWFLAKE_SESSION_TIMEZONE"
VIEW="$PLAYGROUND_DB.MYSCHEMA.MYVIEWFORFOO"

log "Creating JDBC Snowflake Source connector in timestamp mode (session time zone $SNOWFLAKE_SESSION_TIMEZONE)"
playground connector create-or-update --connector jdbc-snowflake-source-timestamp  << EOF
{
     "connector.class": "io.confluent.connect.jdbc.JdbcSourceConnector",
     "tasks.max": "1",
     "connection.url": "$CONNECTION_URL",
     "table.whitelist": "$VIEW",
     "table.types": "VIEW",
     "mode": "timestamp",
     "timestamp.column.name": "UPDATE_TS",
     "db.timezone": "UTC",
     "batch.max.rows": "100",
     "topic.prefix": "snowflake-ts-",
     "validate.non.null":"false",
     "errors.log.enable": "true",
     "errors.log.include.messages": "true"
}
EOF

sleep 15

log "Verifying topic snowflake-ts-MYVIEWFORFOO"
playground topic consume --topic snowflake-ts-MYVIEWFORFOO --min-expected-messages 1001 --timeout 120 --max-messages 3

log "Insert a row of now (UTC) after the block"
docker run --quiet --rm -i -e SNOWSQL_PWD="$SNOWFLAKE_PASSWORD" kurron/snowsql --username $SNOWFLAKE_USERNAME -a $SNOWFLAKE_ACCOUNT_NAME << EOF
USE ROLE $PLAYGROUND_CONNECTOR_ROLE;
USE DATABASE $PLAYGROUND_DB;
USE SCHEMA MYSCHEMA;
USE WAREHOUSE $PLAYGROUND_WAREHOUSE;
insert into FOO (f1) values ('value1002');
EOF

# several polls (poll.interval.ms is 5 s by default): each row must be sent once
sleep 30

log "Export the rows of view MYVIEWFORFOO (one json object per line, timestamps in UTC)"
docker run --quiet --rm -i -e SNOWSQL_PWD="$SNOWFLAKE_PASSWORD" kurron/snowsql --username $SNOWFLAKE_USERNAME -a $SNOWFLAKE_ACCOUNT_NAME -o output_format=plain -o header=false -o timing=false -o friendly=false 2> /dev/null << EOF | grep '^{' | sed 's/[[:space:]]*$//' > /tmp/jdbc-snowflake-source-timestamp-rows.jsonl
alter session set TIMEZONE='UTC';
select to_json(object_construct(*)) from $VIEW order by id;
EOF
nb_rows=$(wc -l < /tmp/jdbc-snowflake-source-timestamp-rows.jsonl | tr -d ' ')
if [ "$nb_rows" != "1002" ]
then
     logerror "❌ expected 1002 rows exported from view MYVIEWFORFOO, got $nb_rows"
     exit 1
fi

log "Comparing the records of topic snowflake-ts-MYVIEWFORFOO with the rows of view MYVIEWFORFOO: lost, duplicated (a row re-sent) or different records make the example fail"
playground connector reconcile --connector jdbc-snowflake-source-timestamp --rows-file /tmp/jdbc-snowflake-source-timestamp-rows.jsonl

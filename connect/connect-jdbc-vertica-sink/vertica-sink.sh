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

if [ ! -f ${DIR}/vertica-jdbc.jar ]
then
     # install deps
     # vertica.com/client_drivers now redirects to a Rocket Software page: get the same driver version from Maven Central
     log "Getting vertica-jdbc.jar 10.0.1-0 from Maven Central"
     curl -fsSL --retry 3 -o ${DIR}/vertica-jdbc.jar.tmp https://repo1.maven.org/maven2/com/vertica/jdbc/vertica-jdbc/10.0.1-0/vertica-jdbc-10.0.1-0.jar
     mv ${DIR}/vertica-jdbc.jar.tmp ${DIR}/vertica-jdbc.jar
fi


cd ../../connect/connect-jdbc-vertica-sink

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/
cp ../../connect/connect-jdbc-vertica-sink/vertica-jdbc.jar ../../confluent-hub/confluentinc-kafka-connect-jdbc/lib/vertica-jdbc.jar
cd -
PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.yml"

playground container logs --container vertica --wait-for-log "Vertica is now running" --max-wait 600
log "VERTICA has started!"

log "Create the table and insert data."
playground container exec --container vertica --command "/opt/vertica/bin/vsql -hlocalhost -Udbadmin" << EOF
CREATE SCHEMA docker.docker;
create table docker.mytable(f1 varchar(20));
EOF

sleep 2

log "Sending messages to topic mytable"
playground topic produce -t mytable --nb-messages 10 --forced-value '{"f1":"value%g"}' << 'EOF'
{
  "type": "record",
  "name": "myrecord",
  "fields": [
    {
      "name": "f1",
      "type": "string"
    }
  ]
}
EOF

log "Creating JDBC Vertica sink connector"
playground connector create-or-update --connector jdbc-vertica-sink  << EOF
{
  "connector.class" : "io.confluent.connect.jdbc.JdbcSinkConnector",
  "tasks.max" : "1",
  "connection.url": "jdbc:vertica://vertica:5433/docker?user=dbadmin&password=",
  "auto.create": "true",
  "topics": "mytable"
}
EOF

sleep 10

log "Check data is in Vertica"
playground container exec --container vertica --command "/opt/vertica/bin/vsql -hlocalhost -Udbadmin" > /tmp/result.log  2>&1 <<-EOF
select * from docker.mytable;
EOF
cat /tmp/result.log
grep "value1" /tmp/result.log

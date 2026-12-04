#!/bin/bash
set -e

DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

if connect_cp_version_greater_than_8 && [ ! -z "$CONNECTOR_TAG" ] && ! version_gt $CONNECTOR_TAG "2.1.15"
then
     logwarn "minimal supported connector version is 2.1.16 for CP 8.0"
     logwarn "see https://docs.confluent.io/platform/8.0/connect/supported-connector-version.html#"
     exit 111
fi

# Need to create the TIBCO EMS image using https://github.com/mikeschippers/docker-tibco
cd ../../connect/connect-jms-tibco-sink/docker-tibco/
get_3rdparty_file "TIB_ems-ce_8.5.1_linux_x86_64.zip"
cd -
if [ ! -f ../../connect/connect-jms-tibco-sink/docker-tibco/TIB_ems-ce_8.5.1_linux_x86_64.zip ]
then
     logerror "❌ ../../connect/connect-jms-tibco-sink/docker-tibco/ does not contain TIBCO EMS zip file TIB_ems-ce_8.5.1_linux_x86_64.zip"
     exit 1
fi

if [ ! -f ../../connect/connect-jms-tibco-sink/tibjms.jar ]
then
     log "../../connect/connect-jms-tibco-sink/tibjms.jar missing, will get it from ../../connect/connect-jms-tibco-sink/docker-tibco/TIB_ems-ce_8.5.1_linux_x86_64.zip"
     rm -rf /tmp/TIB_ems-ce_8.5.1
     unzip ../../connect/connect-jms-tibco-sink/docker-tibco/TIB_ems-ce_8.5.1_linux_x86_64.zip -d /tmp/
     tar xvfz /tmp/TIB_ems-ce_8.5.1/tar/TIB_ems-ce_8.5.1_linux_x86_64-java_client.tar.gz opt/tibco/ems/8.5/lib/tibjms.jar
     tar xvfz /tmp/TIB_ems-ce_8.5.1/tar/TIB_ems-ce_8.5.1_linux_x86_64-java_client.tar.gz opt/tibco/ems/8.5/lib/jms-2.0.jar
     cp ../../connect/connect-jms-tibco-sink/opt/tibco/ems/8.5/lib/tibjms.jar ../../connect/connect-jms-tibco-sink/
     cp ../../connect/connect-jms-tibco-sink/opt/tibco/ems/8.5/lib/jms-2.0.jar ../../connect/connect-jms-tibco-sink/
     rm -rf ../../connect/connect-jms-tibco-sink/opt
fi

if test -z "$(docker images -q tibems:latest)"
then
     log "Building TIBCO EMS docker image..it can take a while..."
     OLDDIR=$PWD
     cd ../../connect/connect-jms-tibco-sink/docker-tibco
     # EMS is x86_64 only: both images are built for linux/amd64 (emulated on ARM64)
     if ! docker build --platform linux/amd64 -t tibbase:1.0.0 ./tibbase > /tmp/tibems-build.log 2>&1 || ! docker build --platform linux/amd64 -t tibems:latest . -f ./tibems/Dockerfile >> /tmp/tibems-build.log 2>&1
     then
          logerror "❌ failed to build the TIBCO EMS docker image, see /tmp/tibems-build.log"
          tail -20 /tmp/tibems-build.log
          exit 1
     fi
     cd ${OLDDIR}
fi


cd ../../connect/connect-jms-tibco-sink

# Copy JAR files to confluent-hub
mkdir -p ../../confluent-hub/confluentinc-kafka-connect-jms-sink/lib/
cp ../../connect/connect-jms-tibco-sink/tibjms.jar ../../confluent-hub/confluentinc-kafka-connect-jms-sink/lib/tibjms.jar
cd -
log "Generating a CA and a server certificate for tibco-ems (PKCS12 keystore read by the EMS server)"
mkdir -p ../../connect/connect-jms-tibco-sink/security
cd ../../connect/connect-jms-tibco-sink/security
playground tools cert create --output-folder "$PWD" --container tibco-ems
chmod 644 tibco-ems.keystore.p12 snakeoil-ca-1.crt
cd -

PLAYGROUND_ENVIRONMENT=${PLAYGROUND_ENVIRONMENT:-"plaintext"}
playground start-environment --environment "${PLAYGROUND_ENVIRONMENT}" --docker-compose-override-file "${PWD}/docker-compose.plaintext.ssl.yml"


log "Sending messages to topic sink-messages"
playground topic produce -t sink-messages --nb-messages 10 << 'EOF'
%g
EOF

log "Checking that the EMS TLS listener (port 7243) presents the certificate signed by our CA"
openssl s_client -connect localhost:7243 -servername tibco-ems -CAfile ../../connect/connect-jms-tibco-sink/security/snakeoil-ca-1.crt < /dev/null 2>/dev/null | grep -E "subject=|Verify return code"

log "Creating JMS TIBCO EMS sink connector (TLS, server certificate validated with our CA)"
playground connector create-or-update --connector jms-tibco-ems-sink-ssl  << EOF
{
     "connector.class": "io.confluent.connect.jms.JmsSinkConnector",
     "tasks.max": "1",
     "topics": "sink-messages",
     "java.naming.provider.url": "tibjmsnaming://tibco-ems:7243",
     "com.tibco.tibjms.naming.security_protocol": "ssl",
     "com.tibco.tibjms.naming.ssl_trusted_certs": "/tmp/snakeoil-ca-1.crt",
     "com.tibco.tibjms.naming.ssl_enable_verify_host": "true",
     "com.tibco.tibjms.naming.ssl_enable_verify_hostname": "true",
     "connection.factory.name": "SSLQueueConnectionFactory",
     "java.naming.factory.initial": "com.tibco.tibjms.naming.TibjmsInitialContextFactory",
     "java.naming.security.principal": "admin",
     "java.naming.security.credentials": "",
     "jms.destination.type": "queue",
     "jms.destination.name": "connector-quickstart",
     "key.converter": "org.apache.kafka.connect.storage.StringConverter",
     "value.converter": "org.apache.kafka.connect.storage.StringConverter",
     "confluent.topic.bootstrap.servers": "broker:9092",
     "confluent.topic.replication.factor": "1"
}
EOF

sleep 5


log "Verify we have received the data in connector-quickstart EMS queue"
playground container exec --container tibco-ems --command "bash" << EOF > /tmp/result.log  2>&1
cd /opt/tibco/ems/8.5/samples/java
export TIBEMS_JAVA=/opt/tibco/ems/8.5/lib
CLASSPATH=\${TIBEMS_JAVA}/jms-2.0.jar:\${CLASSPATH}
CLASSPATH=.:\${TIBEMS_JAVA}/tibjms.jar:\${TIBEMS_JAVA}/tibjmsadmin.jar:\${CLASSPATH}
export CLASSPATH
javac *.java
java tibjmsMsgConsumer -user admin -queue connector-quickstart -nbmessages 10 -timeout 10000
EOF
cat /tmp/result.log
grep "Text=" /tmp/result.log
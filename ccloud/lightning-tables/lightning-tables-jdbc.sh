#!/bin/bash
set -e
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../../scripts/utils.sh

CONFLUENT_JDBC_VERSION=${CONFLUENT_JDBC_VERSION:-"1.0.0"}
SQLLINE_VERSION=${SQLLINE_VERSION:-"1.12.0"}

# a Standard cluster when the example creates one (CLUSTER_NAME not set). playground run exports CLUSTER_TYPE=basic
# when --cluster-type is not passed, so basic can't be told apart from the default: it is replaced by standard
if [ -z "$CLUSTER_NAME" ] && { [ -z "$CLUSTER_TYPE" ] || [ "$CLUSTER_TYPE" == "basic" ]; }
then
    logwarn "🔋 this example creates a Standard cluster, not a Basic one (CLUSTER_TYPE was ${CLUSTER_TYPE:-not set})"
    export CLUSTER_TYPE=standard
fi
bootstrap_ccloud_environment

if [ "$CLUSTER_CLOUD" != "aws" ]
then
    logwarn "⏭️ Lightning Tables are only available on AWS, the cluster is on $CLUSTER_CLOUD"
    exit 111
fi

# confluent rtce and confluent lightning: Confluent CLI 4.82.0 or later
check_confluent_version 4.82.0
# a failure of the command itself (not logged in, API error) is a failure, not a skip
if ! rtce_regions=$(confluent rtce region list --cloud aws -o json)
then
    logerror "❌ confluent rtce region list --cloud aws failed"
    exit 1
fi
if ! echo "$rtce_regions" | jq -e --arg r "$CLUSTER_REGION" '[.. | strings | select(. == $r)] | length > 0' > /dev/null
then
    logwarn "⏭️ Lightning Tables are not available in region $CLUSTER_REGION (see confluent rtce region list --cloud aws)"
    exit 111
fi

ENVIRONMENT=${ENVIRONMENT:-$(playground state get ccloud.ENVIRONMENT)}
CLUSTER_ID=$(confluent kafka cluster describe -o json | jq -r '.id')
TOPIC=lt_orders_jdbc
# the properties file holds the API secret: outside the repository, readable by the user only
WORK_DIR=$(mktemp -d -t lightning-jdbc-XXXXXX)

GLOBAL_API_KEY=""
# set LIGHTNING_KEEP_RESOURCES=1 to keep what the example created (Lightning Table, topic, Global API key) for manual
# inspection and queries: they are billed until you delete them
function keep_resources_summary {
    logwarn "🧰 LIGHTNING_KEEP_RESOURCES is set: nothing is deleted, the Lightning Table is billed until you delete it"
    log "Lightning Table and topic $TOPIC (environment $ENVIRONMENT, cluster $CLUSTER_ID), query it with:"
    log "  confluent lightning query --sql \"SELECT * FROM $TOPIC LIMIT 10\" --environment $ENVIRONMENT --cluster $CLUSTER_ID"
    if [ -n "$GLOBAL_API_KEY" ]
    then
        # the secret can't be retrieved later: kept in a file readable by the user only, never in the logs
        KEEP_FILE="${TMPDIR:-/tmp}/kdp-lightning-tables-jdbc-$GLOBAL_API_KEY.env"
        (umask 077; cat > "$KEEP_FILE" << KEEPEOF
GLOBAL_API_KEY=$GLOBAL_API_KEY
GLOBAL_API_SECRET=$GLOBAL_API_SECRET
TOKEN=$(printf '%s:%s' "$GLOBAL_API_KEY" "$GLOBAL_API_SECRET" | base64 | tr -d '\n')
LIGHTNING_JDBC_PROPERTIES=$WORK_DIR/lightning-jdbc.properties
KEEPEOF
)
        log "Global API key $GLOBAL_API_KEY: key, secret and Basic token in $KEEP_FILE (mode 600)"
        log "JDBC properties file kept in $WORK_DIR/lightning-jdbc.properties, use it with:"
        log "  jdbc:confluent:lightning://?propertiesFile=$WORK_DIR/lightning-jdbc.properties (driver jars in $JARS_DIR)"
    fi
    log "To delete them:"
    log "  confluent rtce rtce-topic delete $TOPIC --environment $ENVIRONMENT --cluster $CLUSTER_ID --force"
    log "  playground topic delete --topic $TOPIC"
    if [ -n "$GLOBAL_API_KEY" ]
    then
        log "  confluent api-key delete $GLOBAL_API_KEY --force; rm -f $KEEP_FILE"
    fi
    log "  rm -rf $WORK_DIR"
}

function cleanup_cloud_resources {
    if [ -n "$LIGHTNING_KEEP_RESOURCES" ]
    then
        keep_resources_summary
        return
    fi
    set +e
    log "Disabling the Lightning Table of topic $TOPIC"
    confluent rtce rtce-topic delete "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --force
    if [ -n "$GLOBAL_API_KEY" ]
    then
        log "Deleting the Global API key $GLOBAL_API_KEY"
        confluent api-key delete "$GLOBAL_API_KEY" --force
    fi
    playground topic delete --topic "$TOPIC"
    rm -rf "$WORK_DIR"
    set -e
}
trap cleanup_cloud_resources EXIT

# a Lightning Table query with the Confluent CLI, rows as a JSON array of objects
function lightning_query {
    confluent lightning query --sql "$1" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" -o json
}

set +e
confluent rtce rtce-topic delete "$TOPIC" --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --force > /dev/null 2>&1
playground topic delete --topic "$TOPIC"
sleep 3
set -e
playground topic create --topic "$TOPIC" --nb-partitions 1

log "Sending 10 orders to topic $TOPIC, Avro value"
playground topic produce -t "$TOPIC" --nb-messages 10 --derive-value-schema-as AVRO << 'EOF'
{
  "type": "record",
  "name": "order",
  "fields": [
    {
      "name": "ORDER_ID",
      "type": {
        "type": "int",
        "arg.properties": {
          "iteration": { "start": 1 }
        }
      }
    },
    {
      "name": "PRODUCT",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["laptop", "phone", "tablet"]
        }
      }
    },
    {
      "name": "QUANTITY",
      "type": {
        "type": "int",
        "arg.properties": {
          "range": { "min": 1, "max": 10 }
        }
      }
    },
    {
      "name": "STATUS",
      "type": {
        "type": "string",
        "arg.properties": {
          "options": ["pending", "shipped", "delivered"]
        }
      }
    }
  ]
}
EOF

log "Enabling the Lightning Table of topic $TOPIC"
confluent rtce rtce-topic create --cloud aws --region "$CLUSTER_REGION" --topic-name "$TOPIC" \
    --description "Customer orders: one row per order event, with ORDER_ID, PRODUCT, QUANTITY and STATUS" \
    --cluster "$CLUSTER_ID" --environment "$ENVIRONMENT" --wait --timeout 30m

log "Waiting for the Lightning Table to be ACTIVE with the 10 orders (checked with confluent lightning query)"
nb_rows=0
for i in $(seq 1 60)
do
    nb_rows=$(lightning_query "SELECT ORDER_ID FROM $TOPIC" 2> /dev/null | jq 'length' 2> /dev/null) || nb_rows=0
    [[ "$nb_rows" =~ ^[0-9]+$ ]] || nb_rows=0
    if [ "$nb_rows" -eq 10 ]
    then
        break
    fi
    sleep 10
done
if [ "$nb_rows" -ne 10 ]
then
    logerror "❌ the Lightning Table of topic $TOPIC has $nb_rows rows after 10 minutes, expected 10"
    lightning_query "SHOW TABLES"
    exit 1
fi
log "✅ the Lightning Table of topic $TOPIC is ACTIVE with the 10 orders"

log "Creating a Global API key: the JDBC driver authenticates with it"
# the key expires the next day (a UTC date: valid through 23:59:59 UTC of that day, 1 day ahead is the minimum), in case
# the cleanup does not run. --expiration needs a Confluent CLI with confluentinc/cli#3500 (not in 4.83), and an
# organization with API key expiration enabled (Early Access): otherwise the server ignores the date
expiration_args=()
if confluent api-key create --help 2>&1 | grep -q -- "--expiration"
then
    expiration_args=(--expiration "$(date -u -d '+1 day' +%F 2> /dev/null || date -u -v+1d +%F)")
else
    logwarn "⏳ this Confluent CLI has no api-key create --expiration: the Global API key does not expire, the cleanup deletes it"
fi
created=$(confluent api-key create --resource global "${expiration_args[@]}" --description "kafka-docker-playground ccloud/lightning-tables jdbc (${USER})" -o json)
GLOBAL_API_KEY=$(echo "$created" | jq -r '.api_key')
GLOBAL_API_SECRET=$(echo "$created" | jq -r '.api_secret')
if [ ${#expiration_args[@]} -gt 0 ]
then
    expiration=$(confluent api-key describe "$GLOBAL_API_KEY" -o json 2> /dev/null | jq -r '[.. | .expiration? // empty] | first // empty')
    if [ -n "$expiration" ]
    then
        log "⏳ the Global API key $GLOBAL_API_KEY expires at the end of $expiration (UTC)"
    else
        logwarn "⏳ the Global API key $GLOBAL_API_KEY has no expiration: API key expiration is not enabled for this organization"
    fi
fi

log "Downloading the Confluent JDBC driver $CONFLUENT_JDBC_VERSION and sqlline $SQLLINE_VERSION (a command-line JDBC client)"
JARS_DIR="${DIR}/jdbc-jars"
mkdir -p "$JARS_DIR"
DRIVER_JAR="confluent-jdbc-${CONFLUENT_JDBC_VERSION}.jar"
SQLLINE_JAR="sqlline-${SQLLINE_VERSION}-jar-with-dependencies.jar"
if [ ! -f "$JARS_DIR/$DRIVER_JAR" ]
then
    curl -fsSL -o "$JARS_DIR/$DRIVER_JAR" "https://packages.confluent.io/maven/io/confluent/jdbc/confluent-jdbc/${CONFLUENT_JDBC_VERSION}/${DRIVER_JAR}"
fi
if [ ! -f "$JARS_DIR/$SQLLINE_JAR" ]
then
    curl -fsSL -o "$JARS_DIR/$SQLLINE_JAR" "https://repo1.maven.org/maven2/sqlline/sqlline/${SQLLINE_VERSION}/${SQLLINE_JAR}"
fi

log "Writing the connection properties: endpoint sql.${CLUSTER_REGION}.aws.confluent.cloud, catalog = environment $ENVIRONMENT, schema = cluster $CLUSTER_ID"
cat > "$WORK_DIR/lightning-jdbc.properties" << EOF
client.lightning-endpoint=sql.${CLUSTER_REGION}.aws.confluent.cloud
client.environment-id=${ENVIRONMENT}
client.lkc-id=${CLUSTER_ID}
client.global-api-key=${GLOBAL_API_KEY}
client.global-api-secret=${GLOBAL_API_SECRET}
EOF
chmod 600 "$WORK_DIR/lightning-jdbc.properties"

cat > "$WORK_DIR/queries.sql" << EOF
!tables
SELECT ORDER_ID, PRODUCT, QUANTITY, STATUS FROM $TOPIC WHERE ORDER_ID = 3;
SELECT ORDER_ID, PRODUCT, STATUS FROM $TOPIC WHERE ORDER_ID >= 4 AND ORDER_ID <= 8 ORDER BY ORDER_ID;
EOF

# sqlline in a Java 17 container (the driver needs Java 17 or later). The empty -n and -p stop sqlline from
# prompting: the driver then reads the key and secret from the properties file. Without a terminal (no -t, CI) sqlline
# gets a "dumb terminal" of width 0 and prints every cell empty ("|  |"): --maxWidth gives the tables their width
function run_sqlline {
    docker run --rm \
        -v "$JARS_DIR:/jars:ro" \
        -v "$WORK_DIR:/work:ro" \
        eclipse-temurin:17-jre \
        java -cp "/jars/$SQLLINE_JAR:/jars/$DRIVER_JAR" sqlline.SqlLine \
            -d io.confluent.jdbc.avatica.ConfluentJdbcDriver \
            -u "jdbc:confluent:lightning://?propertiesFile=/work/lightning-jdbc.properties" \
            -n "" -p "" \
            --showWarnings=false \
            --maxWidth=1000 \
            --run=/work/queries.sql
}

log "Running the queries with sqlline: !tables, a point lookup and a range scan"
output=""
for i in $(seq 1 12)
do
    # a new API key takes a moment to be usable
    output=$(run_sqlline 2>&1) || true
    if echo "$output" | grep -q "row selected\|rows selected"
    then
        break
    fi
    sleep 10
done
echo "$output"

# a cell of the !tables result table ("| lt_orders_jdbc |"): sqlline also echoes the SELECT lines of queries.sql,
# which contain the topic name too
if ! echo "$output" | grep -qE "\| *${TOPIC} *\|"
then
    logerror "❌ !tables does not list $TOPIC"
    exit 1
fi
log "✅ !tables lists $TOPIC"
if ! echo "$output" | grep -q "^1 row selected"
then
    logerror "❌ the point lookup on ORDER_ID = 3 did not return 1 row"
    exit 1
fi
log "✅ the point lookup returns 1 row"
if ! echo "$output" | grep -q "^5 rows selected"
then
    logerror "❌ the range scan on ORDER_ID between 4 and 8 did not return 5 rows"
    exit 1
fi
log "✅ the range scan returns 5 rows"

topic="${args[--topic]}"
verbose="${args[--verbose]}"
debug="${args[--debug]}"
nb_messages="${args[--nb-messages]}"
nb_partitions="${args[--nb-partitions]}"
value="${args[--value]}"
key="${args[--key]}"
headers="${args[--headers]}"
forced_key="${args[--forced-key]}"
forced_value="${args[--forced-value]}"
generate_only="${args[--generate-only]}"
tombstone="${args[--tombstone]}"
compatibility="${args[--compatibility]}"
key_subject_name_strategy="${args[--key-subject-name-strategy]}"
value_subject_name_strategy="${args[--value-subject-name-strategy]}"
validate="${args[--validate]}"
record_size="${args[--record-size]}"
keep_size_limits="${args[--keep-size-limits]}"
max_nb_messages_per_batch="${args[--max-nb-messages-per-batch]}"
max_nb_messages_to_generate="${args[--max-nb-messages-to-generate]}"
sleep_time_between_batch="${args[--sleep-time-between-batch]}"
compression_codec="${args[--compression-codec]}"
value_schema_id="${args[--value-schema-id]}"
no_null="${args[--no-null]}"
consume="${args[--consume]}"
delete_topic="${args[--delete-topic]}"
derive_key_schema_as="${args[--derive-key-schema-as]}"
derive_value_schema_as="${args[--derive-value-schema-as]}"
schema_id_in_header="${args[--schema-id-in-header]}"
value_format="${args[--value-format]}"
key_format="${args[--key-format]}"
throughput="${args[--throughput]}"
transactional_id="${args[--transactional-id]}"
transaction="${args[--transaction]}"
transaction_timeout="${args[--transaction-timeout]}"

# Convert the space delimited string to an array
eval "validate_config=(${args[--validate-config]})"
eval "producer_property=(${args[--producer-property]})"
bootstrap_server_override="${args[--bootstrap-server]}"
eval "serializer_property=(${args[--serializer-property]})"
eval "tool_env_vars=(${args[--env]})"
eval "references=(${args[--reference]})"
duration="${args[--duration]}"
background="${args[--background]}"
stop_background="${args[--stop]}"
status_background="${args[--status]}"

# background producers (--background): one set of files per producer in $background_dir, named <topic>-<date>-<pid>:
# .info (what it produces), .pid, .log, .progress (records sent so far), .stop (asks it to stop), .rc (exit code)
background_dir="/tmp/playground-topic-produce"

function background_value () {
    sed -n "s/^$2=//p" "$1" 2> /dev/null | head -1
}

# one line per background producer of $topic
function background_producer_status () {
    local info="$1" id pid rc sent rate started dur nb state
    id=$(basename "$info" .info)
    pid=$(cat "$background_dir/$id.pid" 2> /dev/null)
    sent=$(cat "$background_dir/$id.progress" 2> /dev/null)
    rate=$(background_value "$info" rate)
    started=$(background_value "$info" started)
    dur=$(background_value "$info" duration)
    nb=$(background_value "$info" nb_messages)
    if [[ -n "$pid" ]] && kill -0 "$pid" 2> /dev/null && [ ! -f "$background_dir/$id.rc" ]
    then
        state="🟢 running"
    else
        rc=$(cat "$background_dir/$id.rc" 2> /dev/null)
        if [ "$rc" == "0" ]
        then
            state="✅ ended"
        else
            state="❌ ended (exit code ${rc:-unknown})"
        fi
    fi
    log "🌙 $id: $state, ${sent:-0} records sent, rate ${rate:-no limit}/s, since $started${dur:+, for $dur}$( [ "$nb" != "-1" ] && echo ", at most $nb records")"
    log "   📄 log: $background_dir/$id.log"
}

# $1 and all its descendants, one pid per line
function background_process_tree () {
    local child
    echo "$1"
    for child in $(pgrep -P "$1" 2> /dev/null)
    do
        background_process_tree "$child"
    done
}

if [[ -n "$stop_background" ]] || [[ -n "$status_background" ]]
then
    infos=()
    for info in "$background_dir"/*.info
    do
        [ -f "$info" ] || continue
        [ "$(background_value "$info" topic)" == "$topic" ] && infos+=("$info")
    done
    if [ ${#infos[@]} -eq 0 ]
    then
        log "💤 no background producer for topic $topic"
        exit 0
    fi
    if [[ -n "$status_background" ]]
    then
        for info in "${infos[@]}"
        do
            background_producer_status "$info"
        done
        log "🛑 to stop: playground topic produce --topic $topic --stop"
        exit 0
    fi
    rc_all=0
    for info in "${infos[@]}"
    do
        id=$(basename "$info" .info)
        pid=$(cat "$background_dir/$id.pid" 2> /dev/null)
        if [[ -n "$pid" ]] && kill -0 "$pid" 2> /dev/null
        then
            log "🛑 stopping background producer $id (pid $pid)"
            touch "$background_dir/$id.stop"
            # the producer flushes the records it has, then exits: it can hang when the brokers are unreachable
            for _ in $(seq 1 60)
            do
                kill -0 "$pid" 2> /dev/null || break
                sleep 1
            done
            if kill -0 "$pid" 2> /dev/null
            then
                # its processes, listed before they go (kill_tree reparents nothing it kills), killed for good if TERM
                # was not enough
                tree=$(background_process_tree "$pid")
                kill_tree "$pid"
                sleep 2
                for p in $tree
                do
                    kill -9 "$p" 2> /dev/null || true
                done
                logwarn "⏱️ $id did not stop within 60 seconds (brokers unreachable?): killed after $(cat "$background_dir/$id.progress" 2> /dev/null || echo 0) records, the last ones may not have been sent"
                logwarn "   📄 log: $background_dir/$id.log"
                rm -f "$background_dir/$id.info" "$background_dir/$id.pid" "$background_dir/$id.progress" "$background_dir/$id.stop" "$background_dir/$id.rc"
                rc_all=1
                continue
            fi
        fi
        summary=$(grep -E "📤 produced [0-9]+ records|❌" "$background_dir/$id.log" 2> /dev/null | tail -1 | sed -E 's/^.*(📤|❌)/\1/')
        rc=$(cat "$background_dir/$id.rc" 2> /dev/null)
        if [ "$rc" == "0" ]
        then
            log "✅ $id: ${summary:-ended}"
        else
            logerror "❌ $id ended with exit code ${rc:-unknown}${summary:+: $summary}"
            logerror "   📄 log: $background_dir/$id.log"
            rc_all=1
        fi
        rm -f "$background_dir/$id.info" "$background_dir/$id.pid" "$background_dir/$id.progress" "$background_dir/$id.stop" "$background_dir/$id.rc"
    done
    exit $rc_all
fi

if [[ -n "$background" ]]
then
    if [[ -n "$transactional_id" ]] || [[ -n "$consume" ]] || [[ -n "$generate_only" ]]
    then
        logerror "❌ --background can't be used with --transactional-id, --consume or --generate-only"
        exit 1
    fi
fi

duration_seconds=0
if [[ -n "$duration" ]]
then
    if [[ ! "$duration" =~ ^[0-9]+[smh]?$ ]] || [[ "$duration" =~ ^0+[smh]?$ ]]
    then
        logerror "❌ --duration $duration is not valid: seconds, or a number with a unit s, m or h, e.g. 90s, 10m, 1h"
        exit 1
    fi
    case "$duration" in
        *h) duration_seconds=$(( ${duration%h} * 3600 )) ;;
        *m) duration_seconds=$(( ${duration%m} * 60 )) ;;
        *s) duration_seconds=${duration%s} ;;
        *) duration_seconds=$duration ;;
    esac
fi
# --nb-messages left to its default with --duration or --background: records until the end of --duration, or --stop
if [ "$nb_messages" == "1" ] && { [[ -n "$duration" ]] || [[ -n "$background" ]]; }
then
    nb_messages=-1
fi

function identify_schema() {
    schema_file=$1
    type=$2

    forced_format=""
    if [ "$type" == "value" ]
    then
        forced_format="$value_format"
    elif [ "$type" == "key" ]
    then
        forced_format="$key_format"
    fi

    if [ "$forced_format" != "" ]
    then
        log "🔮 $type schema type is set to $forced_format with --$type-format"
        schema_type=$forced_format
    elif grep -qE "proto3|proto2" $schema_file || grep -qE '^[[:space:]]*message[[:space:]]+[A-Za-z_][A-Za-z0-9_]*[[:space:]]*[{]' $schema_file
    then
        log "🔮 $type schema was identified as protobuf"
        schema_type=protobuf
    elif grep -q "\"type\"\s*:\s*\"object\"" $schema_file || grep -q "\"\\\$schema\"\s*:" $schema_file
    then
        log "🔮 $type schema was identified as json schema"
        schema_type=json-schema
    elif grep -q "\"_meta" $schema_file
    then
        log "🔮 $type schema was identified as json"
        schema_type=json
    elif grep -q "CREATE TABLE" $schema_file
    then
        log "🔮 $type schema was identified as sql"
        schema_type=sql
    elif grep -q "arg.properties" $schema_file
    then
        log "🔮 $type schema was identified as datagen"
        schema_type=datagen
    elif grep -q "\"type\"\s*:\s*\"record\"" $schema_file
    then
        log "🔮 $type schema was identified as avro"
        schema_type=avro
    elif grep -xqE '"(null|boolean|int|long|float|double|bytes|string)"' $schema_file
    then
        log "🔮 $type schema was identified as avro (single line surrounded by double quotes)"
        schema_type=avro
    else
        log "📢 $type no known schema could be identified, payload will be sent as raw data"
        schema_type=raw
    fi
}

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
if [ -n "$PG_VERBOSE_MODE" ]
then
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi
# debug
if [[ -n "$debug" ]]
then
    log "🐞 debug mode is on"
fi

# files copied into a container ($container_files_owner:$container_files), and the staging topic of --transactional-id
# ($staging_topic): removed at exit, whatever the way out (failure, ctrl-c)
container_files_owner=""
container_files=()
staging_topic=""
function produce_cleanup() {
    # --background: the subshell producing the records owns the files
    if [[ -n "$background_started" ]]
    then
        return
    fi
    if [[ -n "$staging_topic" ]]
    then
        playground topic delete --topic "$staging_topic" > /dev/null 2>&1 || true
    fi
    if [[ -n "$container_files_owner" ]] && [ ${#container_files[@]} -ne 0 ]
    then
        if [[ "$environment" == cfk* ]]
        then
            kubectl -n confluent exec "$container_files_owner" -- rm -f "${container_files[@]}" > /dev/null 2>&1 || true
        else
            # as root: docker cp keeps the uid of the host, and /tmp has the sticky bit
            docker exec -u 0 "$container_files_owner" rm -f "${container_files[@]}" > /dev/null 2>&1 || true
        fi
    fi
    if [[ -n "$debug" ]]
    then
        code $tmp_dir
    elif [ -z "$PG_VERBOSE_MODE" ]
    then
        rm -rf $tmp_dir
    fi
}
trap produce_cleanup EXIT
# unique per run, for the files copied into a container: two runs at the same time (an infinite producer in the
# background and another produce) must not overwrite each other's schema
run_id="pg-produce-$$-$RANDOM"

# copies $1 to $2:$3, fails the command when it can't (the console producer would then read another run's file)
function copy_to_container() {
    if ! playground container cp --source "$1" --destination "$2:$3" > /dev/null 2>&1
    then
        logerror "❌ could not copy $1 to container $2 ($3)"
        exit 1
    fi
    container_files_owner="$2"
    container_files+=("$3")
}

if [[ -n "$value_format" ]] && [[ -n "$derive_value_schema_as" ]]
then
    logerror "❌ --value-format and --derive-value-schema-as cannot be used together"
    exit 1
fi
if [[ -n "$key_format" ]] && [[ -n "$derive_key_schema_as" ]]
then
    logerror "❌ --key-format and --derive-key-schema-as cannot be used together"
    exit 1
fi
if [[ -n "$key_format" ]] && [[ ! -n "$key" ]]
then
    logerror "❌ --key-format is set but not --key"
    exit 1
fi

# separates headers, key and value in the records sent to the console producer: the ascii unit separator
# never shows up in generated data, unlike "|" which can be part of a key, a value or a header
record_separator=$'\x1f'
# replaced by the number of the record in a key like key1 (see render_batch)
key_number_marker=$'\x1e'
key_number_start=""

# records to send, %g being replaced by a counter that goes on from one batch to the next, starting at $2
function render_batch() {
    head -n "$1" "$output_final_file" | KEY_NUMBER_START="$key_number_start" MARKER="$key_number_marker" awk -v counter="$2" '
    BEGIN {
        # awk rather than bash arithmetic: a leading zero (key007) must be kept and must not be read as octal (key08)
        n = ENVIRON["KEY_NUMBER_START"]
        fmt = (length(n) > 1 && substr(n, 1, 1) == "0") ? "%0" length(n) ".0f" : "%.0f"
    }
    {
        if (n != "") gsub(ENVIRON["MARKER"], sprintf(fmt, n + counter - 1))
        gsub("%g", counter)
        counter++
        print
    }'
}
key_schema_file=$tmp_dir/key_schema
value_schema_file=$tmp_dir/value_schema

if [ "$value" = "-" ]
then
    if [[ ! -n "$tombstone" ]]
    then
        # stdin: a terminal, or an empty stdin (a script, CI, an agent: stdin is not a terminal but has nothing) is
        # the same, no schema was given
        value_content=""
        # with --forced-value, the schema may come on stdin (a heredoc, a file: the forced value is then sent with that
        # schema), or not at all: stdin is only read when it has data ready, never waited on (a pipe that a caller keeps
        # open without writing to it made the command hang forever on cat)
        if [ ! -t 0 ] && { [[ -z "$forced_value" ]] || read -r -t 0; }
        then
            value_content=$(cat "$value")
        fi
        if [[ -n "${value_content//[[:space:]]/}" ]]
        then
            echo "$value_content" > $value_schema_file
        elif [[ -n "$forced_value" ]]
        then
            # --forced-value alone: the payload is the schema-less value itself
            echo "$forced_value" > $value_schema_file
        else
            logerror "❌ stdin is empty you probably forgot to set --value !"
            exit 1
        fi
    fi
else
    if [ -f "$value" ]
    then
        cp "$value" "$value_schema_file"
    elif [[ $value == @* ]] || [[ $value == *predefined-schemas/* ]]
    then
        # this is a predefined schema file
        predefined_folder="$root_folder/scripts/cli/"
        predefined_selection=$(echo "$value" | cut -d "@" -f 2)
        cp "$predefined_folder/$predefined_selection" "$value_schema_file"
    else
        value_content=$value
        echo "$value_content" > "$value_schema_file"
    fi
fi

is_value_datagen=0
identify_schema "$value_schema_file" "value" > /dev/null 2>&1
if [[ "$schema_type" == "datagen" ]]
then
    is_value_datagen=1
fi

get_environment_used

if [[ -n "$bootstrap_server_override" ]] && [[ "$environment" == "ccloud" ]]
then
    logerror "❌ --bootstrap-server is not supported with ccloud: the bootstrap server and its security come from the Confluent Cloud account"
    exit 1
fi
get_sr_url_and_security

if [ "$nb_messages" -lt 1 ] && [ "$nb_messages" != "-1" ]
then
    logerror "❌ --nb-messages must be greater than 0, or -1 for an infinite flow"
    exit 1
fi

if [[ -n "$transactional_id" ]]
then
    if [[ "$environment" == "ccloud" ]]
    then
        logerror "❌ --transactional-id is not available on Confluent Cloud"
        exit 1
    fi
    if [ "$nb_messages" == "-1" ]
    then
        logerror "❌ --transactional-id can't be used with --nb-messages -1: the records are sent in one transaction"
        exit 1
    fi
fi


get_connect_image

if version_gt $CP_CONNECT_TAG "5.4.99"
then
    parameter_for_list_broker="--bootstrap-server"
else
    parameter_for_list_broker="--broker-list"
fi

if version_gt $CP_CONNECT_TAG "7.9.99"
then
    tool_log4j_jvm_arg="-Dlog4j2.configurationFile=file:/etc/kafka/tools-log4j2.yaml"
else
    tool_log4j_jvm_arg="-Dlog4j.configuration=file:/etc/kafka/tools-log4j.properties"
fi

# JVM options of the console producer, passed in the *_LOG4J_OPTS variables as KAFKA_OPTS and SCHEMA_REGISTRY_OPTS
# can be set by the container (2way-ssl). The JDK 25 options are added once the container is known (get_tool_jdk_jvm_args)
tool_jvm_args="$tool_log4j_jvm_arg"

if version_gt $CP_CONNECT_TAG "8.1.99"
then
    property_name="--reader-property"
    producer_property_name="--command-property"
    producer_config_name="--command-config"
else
    property_name="--property"
    producer_property_name="--producer-property"
    producer_config_name="--producer.config"
fi

sr_url_cli="http://schema-registry:8081"
security=""
if [[ "$environment" == cfk* ]]
then
    bootstrap_server="kafka:9071"
    container="connect-0"
    sr_url_cli="http://schemaregistry:8081"
    if [[ "$environment" == "cfk-rbac" ]]
    then
        security="$property_name basic.auth.credentials.source=USER_INFO $property_name schema.registry.basic.auth.user.info=clientAvroCli:clientAvroCli $producer_config_name $cfk_rbac_client_properties"
    fi
elif [[ "$environment" == mdc* ]]
then
    get_mdc_client "$producer_config_name" producer
elif [[ "$environment" == "kerberos" ]] || [[ "$environment" == "ssl_kerberos" ]]
then
    get_broker_container
    # the GSSAPI client builds the broker principal from the bootstrap host: a short
    # name only becomes the FQDN through Docker's reverse DNS, not podman's
    bootstrap_server="${broker_container}.kerberos-demo.local:9092"
    get_connect_container
    container=$connect_container
    container="client"
    security="$producer_config_name /etc/kafka/producer.properties"

    docker exec -i client kinit -k -t /var/lib/secret/kafka-connect.key connect
elif [[ "$environment" == ansible* ]]
then
    # environment/ansible*: the security cp-ansible rendered, client.properties of the connect host written by
    # environment/ansible/start.sh (absent with plaintext), and the truststore of that host for an https schema registry
    get_broker_container
    bootstrap_server="$broker_container:9092"
    get_connect_container
    container=$connect_container
    ansible_client_properties=$(docker exec "$container" cat /etc/kafka/client.properties 2> /dev/null || true)
    if [ -n "$ansible_client_properties" ]
    then
        # the listener of the component (connect can be moved to another listener than 9092)
        bootstrap_server=$(ansible_client_bootstrap "$container")
        security="$producer_config_name /etc/kafka/client.properties"
    fi
    # RBAC: the schema registry asks for the MDS super user of the inventory
    ansible_basic_auth=$(ansible_rest_basic_auth)
    if [ -n "$ansible_basic_auth" ]
    then
        security="$property_name basic.auth.credentials.source=USER_INFO $property_name basic.auth.user.info=${ansible_basic_auth#-u } $security"
    fi
    if [ "$(ansible_rest_scheme schema-registry)" == "https" ]
    then
        sr_url_cli="https://schema-registry:8081"
        security="$property_name schema.registry.ssl.truststore.location=$(echo "$ansible_client_properties" | sed -n 's/^ssl.truststore.location=//p' | head -1) $property_name schema.registry.ssl.truststore.password=$(echo "$ansible_client_properties" | sed -n 's/^ssl.truststore.password=//p' | head -1) $security"
    fi
elif [[ "$environment" == *"ssl"* ]]
then
    get_broker_container
    bootstrap_server="$broker_container:9092"
    get_connect_container
    container=$connect_container
    sr_url_cli="https://schema-registry:8081"
    security="$property_name schema.registry.ssl.truststore.location=/etc/kafka/secrets/kafka.client.truststore.jks $property_name schema.registry.ssl.truststore.password=confluent $property_name schema.registry.ssl.keystore.location=/etc/kafka/secrets/kafka.client.keystore.jks $property_name schema.registry.ssl.keystore.password=confluent $producer_config_name /etc/kafka/secrets/client_without_interceptors.config"
elif [[ "$environment" == "rbac-sasl-plain" ]]
then
    get_broker_container
    bootstrap_server="$broker_container:9092"
    get_connect_container
    container=$connect_container
    security="$property_name basic.auth.credentials.source=USER_INFO $property_name schema.registry.basic.auth.user.info=clientAvroCli:clientAvroCli $producer_config_name /etc/kafka/secrets/client_without_interceptors.config"
elif [[ "$environment" == "rbac-oauth" ]]
then
    get_broker_container
    bootstrap_server="$broker_container:9092"
    get_connect_container
    container=$connect_container
    # Kafka: Keycloak client superuser (/tmp/client.properties), Schema Registry: Keycloak client client
    security="$property_name bearer.auth.credentials.source=OAUTHBEARER $property_name bearer.auth.issuer.endpoint.url=http://keycloak:8080/realms/kafka/protocol/openid-connect/token $property_name bearer.auth.client.id=client $property_name bearer.auth.client.secret=client-secret $producer_config_name /tmp/client.properties"
elif [[ "$environment" == "ldap-authorizer-sasl-plain" ]]
then
    get_broker_container
    bootstrap_server="$broker_container:9092"
    get_connect_container
    container=$connect_container
    security="$producer_config_name /service/kafka/users/client.properties"
elif [[ "$environment" == "sasl-plain" ]] || [[ "$environment" == "sasl-scram" ]] || [[ "$environment" == "ldap-sasl-plain" ]] || [[ "$environment" == "sasl-oauthbearer" ]]
then
    get_broker_container
    bootstrap_server="$broker_container:9092"
    get_connect_container
    container=$connect_container
    security="$producer_config_name /tmp/client.properties"
elif [[ "$environment" == "ccloud" ]]
then
    get_kafka_docker_playground_dir
    DELTA_CONFIGS_ENV=$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/env.delta

    if [ -f $DELTA_CONFIGS_ENV ]
    then
        source $DELTA_CONFIGS_ENV
    else
        logerror "❌ $DELTA_CONFIGS_ENV has not been generated"
        exit 1
    fi
    if [ ! -f $KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/ak-tools-ccloud.delta ]
    then
        logerror "❌ $KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/ak-tools-ccloud.delta has not been generated"
        exit 1
    fi
else
    get_broker_container
    bootstrap_server="$broker_container:9092"
    get_connect_container
    container=$connect_container
fi

if [[ -n "$delete_topic" ]]
then
    if [[ ! -n "$generate_only" ]]
    then
        log "❌ --delete-topic is set, delete topic if applicable"
        playground topic delete --topic $topic
    fi
fi

if [[ -n "$tombstone" ]]
then
    if [[ ! -n "$key" ]] && [[ ! -n "$forced_key" ]]
    then
        logwarn "--tombstone is set but neither --key or --forced-key are set, forcing key to NULL."
        key="NULL"
    fi
    if ! version_gt $CP_CONNECT_TAG "7.1.99"
    then
        logerror "❌ --tombstone is set but it can be produced only with CP 7.2+"
        exit 1
    fi
    if [[ -n "$forced_key" ]]
    then
        key=$forced_key
    fi
fi

if [[ -n "$schema_id_in_header" ]]
then
    if ! version_gt $CP_CONNECT_TAG "8.1.0"
    then
        logerror "❌ --schema-id-in-header is set but it can only be used with CP 8.1.1+"
        exit 1
    fi
fi

if [[ -n "$headers" ]]
then
    if ! version_gt $CP_CONNECT_TAG "7.1.99"
    then
        logerror "❌ --headers is set but it can be produced only with CP 7.2+"
        exit 1
    fi
fi

if [ "$record_size" != 0 ]
then
    log "💫 --record-size is set, forcing --no-null"
    no_null="true"

    if [ $nb_messages -ge 100000 ] && [ $record_size -ge 10000 ]
    then
        if [ $record_size -ge 100000 ]
        then
            max_nb_messages_to_generate=1
            max_nb_messages_per_batch=1000
            logwarn "💫 --record-size is set with high value $record_size and --nb-messages $nb_messages is also high, forcing --max-nb-messages-to-generate to $max_nb_messages_to_generate and --max-nb-messages-per-batch to $max_nb_messages_per_batch"
        else
            max_nb_messages_to_generate=100
            logwarn "💫 --record-size is set with high value $record_size and --nb-messages $nb_messages is also high, forcing --max-nb-messages-to-generate to $max_nb_messages_to_generate"
        fi
    fi
fi

if [[ ! -n "$key" ]] && [[ -n "$forced_key" ]]
then
    # --forced-key alone: the key itself (with --key, the key schema decides how it is serialized)
    key="$forced_key"
fi

if [[ -n "$key" ]]
then
    if [ -f "$key" ]
    then
        cp "$key" "$key_schema_file"
    elif [[ $key == @* ]] || [[ $key == *predefined-schemas/* ]]
    then
        # this is a predefined schema file
        predefined_folder="$root_folder/scripts/cli"
        predefined_selection=$(echo "$key" | cut -d "@" -f 2)
        cp "$predefined_folder/$predefined_selection" "$key_schema_file"
    else
        echo "$key" > "$key_schema_file"
    fi

    is_key_datagen=0
    identify_schema "$key_schema_file" "key" > /dev/null 2>&1
    if [[ "$schema_type" == "datagen" ]]
    then
        is_key_datagen=1
    fi

    if [[ -n "$derive_key_schema_as" ]] && [[ "$is_key_datagen" == "1" ]]
    then
        log "🍦 --derive-key-schema-as $derive_key_schema_as is used with datagen schema, generating a payload:"
        cp "${key_schema_file}" "$tmp_dir/original_key_datagen.avro"
        schema_file_name="$(basename "${key_schema_file}")"
        docker run --quiet --rm -v "$tmp_dir:/tmp/" vdesabou/avro-random-generator -f "/tmp/$schema_file_name" -i 1 -c > "$tmp_dir/tmp_datagen_key.json" 2> /dev/null
        cat "$tmp_dir/tmp_datagen_key.json"
        set +e
        output=$(playground --output-level ERROR schema derive-schema --schema-type "${derive_key_schema_as}" < "$tmp_dir/tmp_datagen_key.json")
        if [ $? -ne 0 ]
        then
            logerror "❌ schema derivation failed"
            echo "$output"
            exit 1
        else
            log "🪄 generated $derive_key_schema_as schema:"
            echo "$output"
        fi
        set -e
        echo "$output" > ${key_schema_file}
    else 
        if [[ -n "$derive_key_schema_as" ]]
        then
            log "🪄 --derive-key-schema-as $derive_key_schema_as is used"
            set +e
            output=$(playground --output-level ERROR  schema derive-schema --schema-type "${derive_key_schema_as}" < "$key_schema_file")
            if [ $? -ne 0 ]
            then
                logerror "❌ schema derivation failed"
                echo "$output"
                exit 1
            else
                log "🪄 generated $derive_key_schema_as schema:"
                echo "$output"
            fi
            set -e
            echo "$output" > "$key_schema_file"
        fi
    fi
    identify_schema "$key_schema_file" "key"
    key_schema_type=$schema_type
fi

if [[ ! -n "$tombstone" ]]
then
    if [[ -n "$derive_value_schema_as" ]]
    then
        if [[ "$is_value_datagen" == "1" ]]
        then
            log "🍦 --derive-value-schema-as $derive_value_schema_as is used with datagen schema, generating a payload:"
            cp "${value_schema_file}" "$tmp_dir/original_value_datagen.avro"
            schema_file_name="$(basename "${value_schema_file}")"
            docker run --quiet --rm -v "$tmp_dir:/tmp/" vdesabou/avro-random-generator -f "/tmp/$schema_file_name" -i 1 -c > "$tmp_dir/tmp_datagen_value.json" 2> /dev/null
            cat "$tmp_dir/tmp_datagen_value.json"
            set +e
            output=$(playground --output-level ERROR schema derive-schema --schema-type "${derive_value_schema_as}" < "$tmp_dir/tmp_datagen_value.json")
            if [ $? -ne 0 ]
            then
                logerror "❌ schema derivation failed"
                echo "$output"
                exit 1
            else
                log "🪄 generated $derive_value_schema_as schema:"
                echo "$output"
            fi
            set -e
            echo "$output" > $value_schema_file
        else
            log "🪄 --derive-value-schema-as $derive_value_schema_as is used"
            set +e
            output=$(playground --output-level ERROR schema derive-schema --schema-type "${derive_value_schema_as}" < "$value_schema_file")
            if [ $? -ne 0 ]
            then
                logerror "❌ schema derivation failed"
                echo "$output"
                exit 1
            else
                log "🪄 generated $derive_value_schema_as schema:"
                echo "$output"
            fi
            set -e
            echo "$output" > $value_schema_file
        fi
    fi
    identify_schema "$value_schema_file" "value"
    value_schema_type=$schema_type
fi

if [[ -n "$key" ]]
then
    if ([ "$key_schema_type" = "avro" ] || [ "$key_schema_type" = "protobuf" ] || [ "$key_schema_type" = "json-schema" ]) && 
        ([ "$value_schema_type" = "avro" ] || [ "$value_schema_type" = "protobuf" ] || [ "$value_schema_type" = "json-schema" ])
    then
        if [ "$key_schema_type" != "$value_schema_type" ]
        then
            logerror "❌ both key and schemas are set with schema registry aware converters, but they are not the same"
            exit 1
        fi
    fi

    if ([ "$key_schema_type" = "avro" ] || [ "$key_schema_type" = "protobuf" ] || [ "$key_schema_type" = "json-schema" ]) && 
        ([ "$value_schema_type" = "raw" ] || [ "$value_schema_type" = "json" ] || [ "$value_schema_type" = "sql" ] || [ "$value_schema_type" = "datagen" ])
    then
        logerror "❌ key is set with schema registry aware converter, but not value"
        exit 1
    fi
fi

# flag combinations checked before anything is built, created or registered
if [[ ! -n "$key" ]] && [[ -n "$key_subject_name_strategy" ]]
then
    logerror "❌ --key-subject-name-strategy is set but not --key"
    exit 1
fi

if [ "$key_schema_type" != "" ]
then
    case "${key_schema_type}" in
        avro|json-schema|protobuf)

        ;;
        *)
            if [[ -n "$key_subject_name_strategy" ]]
            then
                logerror "❌ --key-subject-name-strategy is set but $key_schema_type is used. This is only valid for avro|json-schema|protobuf"
                exit 1
            fi
        ;;
    esac
fi

if [[ ! -n "$tombstone" ]]
then
    case "${value_schema_type}" in
        avro|json-schema|protobuf)

        ;;
        *)
            if [[ -n "$validate" ]]
            then
                logerror "❌ --validate is set but $value_schema_type is used. This is only valid for avro|json-schema|protobuf"
                exit 1
            fi
            if [[ -n "$value_subject_name_strategy" ]]
            then
                logerror "❌ --value-subject-name-strategy is set but $value_schema_type is used. This is only valid for avro|json-schema|protobuf"
                exit 1
            fi
            if [[ -n "$schema_id_in_header" ]]
            then
                logerror "❌ --schema-id-in-header is set but $value_schema_type is used. This is only valid for avro|json-schema|protobuf"
                exit 1
            fi
        ;;
    esac
fi

# --reference: the schemas used by the value schema. Each one is registered in the subject named after it, which is
# also the name of the reference: the full name of an avro named type (namespace.name, used as a type in the value
# schema), the $id of a json schema (used in a $ref), the import path of a protobuf file (import "x.proto"). A
# reference that uses another reference is registered with it: pass the references in dependency order. The console
# producer gets them with value.refs and registers the value schema with its references. The generators get a
# self-contained view: the avro named types inlined, the json schemas in REFS, the .proto files at their import path.
ref_array_schema_file=$tmp_dir/ref_array_schema
value_generation_schema_file=$value_schema_file
proto_refs_dir=$tmp_dir/proto_refs
value_refs=""
if [ ${#references[@]} -ne 0 ]
then
    if [[ -n "$tombstone" ]]
    then
        logerror "❌ --reference can't be used with --tombstone (there is no value schema)"
        exit 1
    fi
    case "${value_schema_type}" in
        avro|json-schema|protobuf)
        ;;
        *)
            logerror "❌ --reference is set but the value schema is $value_schema_type: only avro, json-schema and protobuf schemas can have references"
            exit 1
        ;;
    esac
    if [[ -n "$value_schema_id" ]]
    then
        logerror "❌ --reference and --value-schema-id can't be used together: the schema with id $value_schema_id is sent with the references it was registered with"
        exit 1
    fi
    if [[ -n "$validate" ]]
    then
        logerror "❌ --reference and --validate can't be used together: the validator parses the value schema alone"
        exit 1
    fi

    # protobuf: the imports of the value schema that the Schema Registry does not provide
    proto_imports=()
    if [ "$value_schema_type" == "protobuf" ]
    then
        while IFS= read -r proto_import
        do
            proto_imports+=("$proto_import")
        done < <(sed -nE 's/^[[:space:]]*import[[:space:]]+((public|weak)[[:space:]]+)?"([^"]+)".*/\3/p' "$value_schema_file" | grep -vE '^(google|confluent)/' || true)
    fi

    refs_json="[]"
    ref_files=()
    i=0
    for ref in "${references[@]}"
    do
        ref_file=$tmp_dir/schema_ref_$i
        ref_files+=("$ref_file")
        ref_file_name=""
        if [ -f "$ref" ]
        then
            cp "$ref" "$ref_file"
            ref_file_name=$(basename "$ref")
        elif [[ $ref == @* ]] || [[ $ref == *predefined-schemas/* ]]
        then
            # a predefined schema file
            ref_selection=$(echo "$ref" | cut -d "@" -f 2)
            cp "$root_folder/scripts/cli/$ref_selection" "$ref_file"
            ref_file_name=$(basename "$ref_selection")
        else
            echo "$ref" > "$ref_file"
        fi

        ref_name=""
        case "${value_schema_type}" in
            avro)
                ref_name=$(jq -r 'if (.name // "") == "" then empty elif (.name | contains(".")) or ((.namespace // "") == "") then .name else "\(.namespace).\(.name)" end' "$ref_file" 2> /dev/null || true)
                if [ "$ref_name" == "" ]
                then
                    logerror "❌ --reference $ref: an avro reference must be a named type (record, enum or fixed), used by its full name (namespace.name) in the value schema"
                    exit 1
                fi
            ;;
            json-schema)
                ref_name=$(jq -r '.["$id"] // empty' "$ref_file" 2> /dev/null || true)
                if [ "$ref_name" == "" ]
                then
                    logerror "❌ --reference $ref: a json schema reference needs a \$id, the value of the \$ref that uses it in the value schema"
                    exit 1
                fi
            ;;
            protobuf)
                if [ "$ref_file_name" != "" ]
                then
                    # a file: the import with the same file name
                    for proto_import in "${proto_imports[@]}"
                    do
                        if [ "$(basename "$proto_import")" == "$ref_file_name" ]
                        then
                            ref_name="$proto_import"
                            break
                        fi
                    done
                else
                    # a schema given inline: the imports in order
                    ref_name="${proto_imports[$i]:-}"
                fi
                if [ "$ref_name" == "" ]
                then
                    logerror "❌ --reference $ref: no matching import in the value schema (imports: ${proto_imports[*]:-none}). A file is matched by its name (import \"address.proto\" for address.proto), an inline schema by the order of the imports"
                    exit 1
                fi
                mkdir -p "$proto_refs_dir/$(dirname "$ref_name")"
                cp "$ref_file" "$proto_refs_dir/$ref_name"
            ;;
        esac

        # the references registered before that this one uses (avro: by its full or its short name)
        ref_refs=$(echo "$refs_json" | jq -c --rawfile content "$ref_file" --arg type "$value_schema_type" '[.[] | select(.name as $n | ($content | contains("\"" + $n + "\"")) or ($type == "avro" and ($content | contains("\"" + ($n | split(".") | last) + "\""))))]')
        ref_version=1
        if [[ ! -n "$generate_only" ]]
        then
            ref_schema_type=$(echo "$value_schema_type" | sed -e 's/^avro$/AVRO/' -e 's/^json-schema$/JSON/' -e 's/^protobuf$/PROTOBUF/')
            # a full request body (with "references", even empty): playground schema register sends it as is
            jq -cn --arg t "$ref_schema_type" --rawfile s "$ref_file" --argjson r "$ref_refs" '{schemaType: $t, schema: $s, references: $r}' > "$ref_file.request"
            log "🖇️ registering schema reference $ref_name in subject $ref_name$( [ "$ref_refs" != "[]" ] && echo " (it uses $(echo "$ref_refs" | jq -r 'map(.name) | join(", ")'))")"
            set +e
            ref_output=$(playground --output-level ERROR schema register --subject "$ref_name" < "$ref_file.request" 2>&1)
            ref_rc=$?
            set -e
            ref_version=$(echo "$ref_output" | jq -r '.version // empty' 2> /dev/null || true)
            if [ $ref_rc -ne 0 ] || ! [[ "$ref_version" =~ ^[0-9]+$ ]]
            then
                logerror "❌ could not register the schema reference $ref_name"
                echo "$ref_output"
                exit 1
            fi
        fi
        refs_json=$(echo "$refs_json" | jq -c --arg n "$ref_name" --argjson v "$ref_version" '. + [{name: $n, subject: $n, version: $v}]')
        ((i=i+1))
    done
    value_refs="$refs_json"
    log "🖇️ the value schema is produced with references $value_refs"

    if [ "$value_schema_type" != "protobuf" ]
    then
        jq -s '.' "${ref_files[@]}" > "$ref_array_schema_file"
    fi
    if [ "$value_schema_type" == "avro" ]
    then
        # avro-tools generates records from a single schema: the referenced named types are inlined
        value_generation_schema_file=$tmp_dir/value_schema_inlined
        if ! docker run --quiet --rm -v "$tmp_dir:/tmp/" -v "${root_folder}/scripts/cli/src/avro-faker/inline-refs.js:/app/inline-refs.js:ro" -e SCHEMA=/tmp/$(basename "$value_schema_file") -e REFS=/tmp/$(basename "$ref_array_schema_file") vdesabou/json-schema-faker node /app/inline-refs.js > "$value_generation_schema_file"
        then
            logerror "❌ could not inline the avro references in the value schema"
            exit 1
        fi
    fi
fi

if [[ -n "$validate" ]]
then
    if [ $nb_messages != 1 ]
    then
        logwarn "--validate is set, ignoring --nb-messages"
        nb_messages=1
    fi
fi

function generate_data() {
    schema_type=$1
    schema_file=$2
    output_file=$3
    type="$4"
    input_file=""
    # written by the protobuf generator, for --record-size
    rm -f "$tmp_dir/record-size-path.json"

    if [[ -n "$max_nb_messages_to_generate" ]]
    then
        log "🔨 --max-nb-messages-to-generate is set with $max_nb_messages_to_generate (it can be slow if number is high)"
        nb_max_messages_to_generate=$max_nb_messages_to_generate
    else 
        if [ "$schema_type" == "json" ] || [ "$schema_type" == "sql" ]
        then
            nb_max_messages_to_generate=1000
        else
            if [ "$record_size" != 0 ] && [ "$type" == "VALUE" ]
            then
                nb_max_messages_to_generate=100
            else
                nb_max_messages_to_generate=100000
            fi
        fi
        if [ $nb_messages = -1 ] && [ $nb_max_messages_to_generate -gt 1000 ]
        then
            nb_max_messages_to_generate=1000
        fi
    fi
    if [ $nb_messages = -1 ]
    then
        nb_messages_to_generate=$nb_max_messages_to_generate
    elif [ $nb_messages -lt $nb_max_messages_to_generate ]
    then
        nb_messages_to_generate=$nb_messages
    else
        nb_messages_to_generate=$nb_max_messages_to_generate
    fi

    if [[ -n "$forced_value" ]] && [ "$type" == "VALUE" ]
    then
        log "☢️ --forced-value is set"
        echo "$forced_value" > $tmp_dir/out.json
    elif [[ -n "$forced_key" ]] && [ "$type" == "KEY" ]
    then
        log "☢️ --forced-key is set"
        echo "$forced_key" > $tmp_dir/out.json
    else
        if [[ -n "$no_null" ]]
        then
            no_null="true"
        else
            no_null="false"
        fi
        case "${schema_type}" in
            json|sql)
                # https://github.com/MaterializeInc/datagen
                set +e
                docker run --quiet --rm -i -v $schema_file:/app/schema.$schema_type materialize/datagen -s schema.$schema_type -n $nb_messages_to_generate --dry-run > $tmp_dir/result.log
                
                nb=$(grep -c "Payload: " $tmp_dir/result.log)
                if [ $nb -eq 0 ]
                then
                    logerror "❌ materialize/datagen failed to produce $schema_type "
                    cat $tmp_dir/result.log
                    exit 1
                fi
                set -e
                cat $tmp_dir/result.log | grep "Payload: " | sed 's/  Payload: //' > $tmp_dir/out.json
            ;;
            avro)
                schema_file_name="$(basename "${schema_file}")"
                docker run --quiet --rm -v $tmp_dir:/tmp/ vdesabou/avro-tools random /tmp/out.avro --schema-file /tmp/$schema_file_name --count $nb_messages_to_generate --no-null "$no_null"
                docker run --quiet --rm -v $tmp_dir:/tmp/ vdesabou/avro-tools tojson /tmp/out.avro > $tmp_dir/out.json
                # avro-tools puts a random first name in every string ("email":"Dolores", "uuid":"Freeman") and a double
                # between 0 and 1 in every double: replace them with faker values picked from the field name (email,
                # phone, city, url, uuid, price, age…), the structure is kept. Best effort: the avro-tools records are
                # sent if it fails
                if docker run --quiet --rm -v $tmp_dir:/tmp/ -v "${root_folder}/scripts/cli/src/avro-faker/enrich.js:/app/avro-enrich.js:ro" -v "${root_folder}/scripts/cli/src/avro-faker/field-names.js:/app/field-names.js:ro" -e SCHEMA=/tmp/$schema_file_name -e INPUT=/tmp/out.json vdesabou/json-schema-faker node /app/avro-enrich.js > $tmp_dir/out_enriched.json 2> $tmp_dir/out_enriched.err && [ -s $tmp_dir/out_enriched.json ]
                then
                    mv $tmp_dir/out_enriched.json $tmp_dir/out.json
                else
                    logwarn "⚠️ could not make the generated avro values realistic, sending the avro-tools values: $(head -c 300 $tmp_dir/out_enriched.err)"
                fi
            ;;
            datagen)
                schema_file_name="$(basename "${schema_file}")"
                # the CLI runs with errexit: without the if, a failure of the generator ended the command after
                # "generating value data..." without any message (#11097)
                if ! docker run --quiet --rm -v $tmp_dir:/tmp/ vdesabou/avro-random-generator -f /tmp/$schema_file_name -i $nb_messages_to_generate -c > $tmp_dir/out.json 2> $tmp_dir/datagen.err || [ ! -s $tmp_dir/out.json ]
                then
                    logerror "❌ avro-random-generator failed to generate records from the datagen schema:"
                    grep -v "^SLF4J:" $tmp_dir/datagen.err | grep -vE "^\s+at " | head -5 >&2
                    if grep -q '"regex"' "$schema_file"
                    then
                        # arg.properties regex goes through Generex (dk.brics.automaton syntax): @ is "any string", so a
                        # bare @ (an email) gives an infinite automaton and a StackOverflowError; & and # are operators too
                        logerror "💡 \"regex\" of arg.properties uses the dk.brics.automaton syntax, where @ (any string), &, #, ~, < and > are operators: write a literal @ as [@], e.g. \"[a-z]{5,8}[@]example[.]com\""
                    fi
                    exit 1
                fi
            ;;
            json-schema)
                # https://github.com/json-schema-faker/json-schema-faker/tree/master/docs
                # scripts/cli/src/json-schema-faker/generate.js of the repo (not the one baked in the image), with the
                # field name rules of avro-faker/field-names.js, plus the path of a plain string field for --record-size
                schema_file_name="$(basename "${schema_file}")"
                refs_env=""
                if [ -f $ref_array_schema_file ]
                then
                    refs_env="-e REFS=/tmp/$(basename "${ref_array_schema_file}")"
                fi
                if ! docker run --quiet --rm -v $tmp_dir:/tmp/ -v "${root_folder}/scripts/cli/src/json-schema-faker/generate.js:/app/generate.js:ro" -v "${root_folder}/scripts/cli/src/avro-faker/field-names.js:/app/field-names.js:ro" -e NB_MESSAGES=$nb_messages_to_generate -e SCHEMA=/tmp/$schema_file_name $refs_env -e NO_NULL="$no_null" -e RECORD_SIZE_PATH_FILE=/tmp/record-size-path.json vdesabou/json-schema-faker > $tmp_dir/out.json
                then
                    logerror "❌ json-schema-faker failed to generate records from the json schema"
                    exit 1
                fi
            ;;
            protobuf)
                # scripts/cli/src/protobuf-faker/generate.js of the repo (not the files baked in the image): proto3 JSON
                # of the first message of the schema, plus the path of its first string field for --record-size
                rm -f "$tmp_dir/record-size-path.json"
                # --reference: the imported .proto files, at their import path
                proto_refs_mount=()
                if [ "$type" == "VALUE" ] && [ -d "$proto_refs_dir" ]
                then
                    proto_refs_mount=(-v "$proto_refs_dir:/app/protobuf-refs:ro" -e PROTO_REFS_DIR=/app/protobuf-refs)
                fi
                if ! docker run -u0 --rm -v $tmp_dir:/tmp/ -v $schema_file:/app/schema.proto "${proto_refs_mount[@]}" -v "${root_folder}/scripts/cli/src/protobuf-faker:/app/protobuf-faker:ro" -e NB_MESSAGES=$nb_messages_to_generate -e RECORD_SIZE_PATH_FILE=/tmp/record-size-path.json vdesabou/protobuf-faker bash -c "bash /app/protobuf-faker/produce.sh; rc=\$?; chown -R $(id -u $USER):$(id -g $USER) /tmp/; exit \$rc" > $tmp_dir/out.json
                then
                    logerror "❌ protobuf-faker failed to generate records from the protobuf schema"
                    exit 1
                fi
            ;;
            raw)
                if jq -e . >/dev/null 2>&1 <<< "$(head -1 "$schema_file")"
                then
                    log "💫 payload is one json per line, one json record per line will be sent"
                    LINE=$(<"$schema_file")
                    printf "%s\n" "$LINE" > $tmp_dir/out.json
                elif jq -e . >/dev/null 2>&1 <<< "$(cat "$schema_file")"
                then
                    log "💫 payload is single json, it will be sent as one record"
                    jq -c . "$schema_file" > $tmp_dir/minified.json
                    LINE=$(<"$tmp_dir/minified.json")
                    printf "%s\n" "$LINE" > $tmp_dir/out.json
                else
                    log "💫 payload is not single json, one record per line will be sent"
                    LINE=$(<"$schema_file")
                    printf "%s\n" "$LINE" > $tmp_dir/out.json
                fi
            ;;
            *)
                logerror "❌ schema_type name not valid ! Should be one of raw, json, avro, json-schema or protobuf"
                exit 1
            ;;
        esac
    fi
    
    if [ "$input_file" = "" ]
    then
        input_file=$tmp_dir/out.json
    fi

    input2_file=$tmp_dir/input2.json
    if [ -f $input2_file ]
    then
        rm -f $input2_file
    fi
    record_size_temp_file_line=$tmp_dir/line.json
    record_size_temp_file_output=$tmp_dir/output.json
    lines_count=0
    counter=0

    if [ $record_size = 0 ] || [ "$type" != "VALUE" ]
    then
        # nothing to change in the records: avoid a slow line by line copy
        if [ $nb_messages = -1 ]
        then
            cp "$input_file" "$input2_file"
        else
            head -n "$nb_messages" "$input_file" > "$input2_file"
        fi
        lines_count=$(wc -l < "$input2_file")
        lines_count=${lines_count// /}
    else
        while IFS= read -r line
        do
            if ! echo "$line" | jq -e .  > /dev/null 2>&1
            then
                echo "${line}PLACEHOLDER" > $record_size_temp_file_output
            else
                echo $line > $record_size_temp_file_line
                new_value="PLACEHOLDER"
                
                # full path of the first string (a nested field, the "string" branch of an avro union, an array item):
                # only that one is replaced, with setpath, whatever the field names
                first_string_path=$(echo "$line" | jq -c '[paths(type == "string")] | first // empty')
                if { [ "$schema_type" == "protobuf" ] || [ "$schema_type" == "json-schema" ]; } && [ -f "$tmp_dir/record-size-path.json" ]
                then
                    # proto3 JSON writes int64, bytes, enums and timestamps as strings too, and a json schema string
                    # can have a format, a pattern or a maxLength: the generator gives a plain string field
                    first_string_path=$(cat "$tmp_dir/record-size-path.json" 2> /dev/null)
                fi

                if [ "$first_string_path" != "" ]
                then
                    if [ $lines_count -eq 0 ]
                    then
                        log "🔮 Replacing first string field $(echo "$first_string_path" | jq -r 'map(tostring) | join(".")') value with long payload"
                    fi
                    jq -c --argjson path "$first_string_path" --arg new_val "$new_value" 'setpath($path; $new_val)' $record_size_temp_file_line > $record_size_temp_file_output
                else 
                    cat "$record_size_temp_file_line" > $record_size_temp_file_output
                    logwarn "😕 could not find string field, that record will not have expected --record-size !"
                fi
            fi

            # The size needed for the new_value
            size_with_placeholder=$(wc -c < $record_size_temp_file_output)

            # The size needed for the new_value
            new_value_size=$((record_size - size_with_placeholder))

            if [[ $new_value_size -gt 0 ]]
            then
                # Create a random alphanumeric string of length new_value_size
                # the input of tr is bounded (about 24% of random bytes are alphanumeric): with SIGPIPE ignored by a
                # parent process, tr reading /dev/urandom without end would never stop after head exits
                new_value_string=$(head -c $((new_value_size * 5 + 256)) /dev/urandom | LC_ALL=C tr -dc 'a-zA-Z0-9' 2> /dev/null | head -c$new_value_size)

                echo -n "$new_value_string" > "$tmp_dir/new_value.txt"

                # Replace placeholder with the content of new_value.txt file in $record_size_temp_file_output
                # Perl can handle very large arguments and perform replacement effectively
                NEW_VALUE_FILE="$tmp_dir/new_value.txt" perl -pi -e 'BEGIN{undef $/; open(my $fh, "<", $ENV{NEW_VALUE_FILE}) or die; $v = <$fh>; close($fh);} s/PLACEHOLDER/$v/s' $record_size_temp_file_output

                cat $record_size_temp_file_output >> "$input2_file"
            else
                log "❌ record-size is too small"
                exit 1
            fi

            lines_count=$((lines_count+1))
            if [ $nb_messages != -1 ]
            then
                if [ $lines_count -ge $nb_messages ]
                then
                    break
                fi
            fi
            counter=$((counter+1))
        done < "$input_file"
    fi

    # the loops below repeat the records forever: with no record at all, they would never end
    if [ ! -s "$input2_file" ]
    then
        logerror "❌ $(echo "$type" | tr '[:upper:]' '[:lower:]') records could not be generated!"
        cat "$input_file" 2>/dev/null | head -5
        exit 1
    fi

    if [ $nb_messages -gt $max_nb_messages_per_batch ] || [ $nb_messages = -1 ]
    then
        set +e
        awk '
        {
            # Store each line in an array indexed by the line number (NR)
            lines[NR] = $0
        }
        END {
            # NR now holds the total number of lines read
            while (1) {
                for (i = 1; i <= NR; i++) {
                    print lines[i]
                }
            }
        }
        ' "$input2_file" | head -n "$max_nb_messages_per_batch" > "$output_file"
        set -e
    elif [ $lines_count -lt $nb_messages ]
    then
        set +e
        awk '
        {
            # Store each line in an array indexed by the line number (NR)
            lines[NR] = $0
        }
        END {
            # NR now holds the total number of lines read
            while (1) {
                for (i = 1; i <= NR; i++) {
                    print lines[i]
                }
            }
        }
        ' "$input2_file" | head -n "$nb_messages" > "$output_file"
        set -e
    else
        cp $input2_file $output_file
    fi
}

output_key_file=$tmp_dir/out_key_final.json
output_value_file=$tmp_dir/out_value_final.json
output_final_file=$tmp_dir/out_final.json
SECONDS=0
if [[ -n "$key" ]]
then
    if [[ -n "$derive_key_schema_as" ]] && [[ "$is_key_datagen" == "1" ]]
    then
        log "✨🍟 generating key data using datagen..."
        generate_data "datagen" "$tmp_dir/original_key_datagen.avro" "$output_key_file" "KEY"
    else
        log "✨ generating key data..."
        generate_data "$key_schema_type" "$key_schema_file" "$output_key_file" "KEY"
    fi
fi
if [[ ! -n "$tombstone" ]]
then
    if [[ -n "$derive_value_schema_as" ]] && [[ "$is_value_datagen" == "1" ]]
    then
        log "✨🍟 generating value data using datagen..."
        generate_data "datagen" "$tmp_dir/original_value_datagen.avro" "$output_value_file" "VALUE"
    else
        log "✨ generating value data..."
        generate_data "$value_schema_type" "$value_generation_schema_file" "$output_value_file" "VALUE"
    fi
    
    nb_generated_messages=$(wc -l < $output_value_file)
else
    nb_generated_messages=$(wc -l < $output_key_file)
fi
nb_generated_messages=${nb_generated_messages// /}
# number of different records, before they are repeated to fill --nb-messages or a batch
nb_distinct_messages=$lines_count

if [ "$nb_generated_messages" == "0" ]
then
    logerror "❌ records could not be generated!"
    exit 1
fi

if [[ -n "$key" ]] && [ "$key_schema_type" = "raw" ] && [[ ! -n "$forced_key" ]]
then
    if [[ $key =~ ^([^0-9]*)([0-9]+)([^0-9]*)$ ]]; then
        prefix="${BASH_REMATCH[1]}"
        number="${BASH_REMATCH[2]}"
        suffix="${BASH_REMATCH[3]}"
        
        log "🗝️ key $key is set with a number $number, it will be used as starting point"
        # the number is a marker replaced when the records are sent (render_batch), so that it goes on from one
        # batch to the next
        key_number_start="$number"
        PREFIX="$prefix" SUFFIX="$suffix" MARKER="$key_number_marker" awk '{ print ENVIRON["PREFIX"] ENVIRON["MARKER"] ENVIRON["SUFFIX"] }' "$output_key_file" > "$tmp_dir/temp_value_file"

        mv "$tmp_dir/temp_value_file" "$output_key_file"
    else
        if [[ "$key" == *%g* ]]
        then
            # %g is replaced by the number of the record when the records are sent (render_batch)
            log "🗝️ key is set with $key, %g being replaced by the number of each record"
        else
            log "🗝️ key is set with a string $key, it will be used for all records"
        fi
        KEY="$key" awk '{ print ENVIRON["KEY"] }' "$output_key_file" > "$tmp_dir/temp_value_file"

        mv "$tmp_dir/temp_value_file" "$output_key_file"
    fi
fi

if [[ -n "$key" ]]
then
    if [[ ! -n "$tombstone" ]]
    then
        # merging key and value files
        paste -d "$record_separator" $output_key_file $output_value_file > $output_final_file
    else
        awk '{ print "NULL" }' "$output_key_file" > "$output_value_file"
        # merging key and value files
        paste -d "$record_separator" $output_key_file $output_value_file > $output_final_file
    fi
else
    cp $output_value_file $output_final_file
fi

# headers need to be set first
if [[ -n "$headers" ]]
then
    log "🚏 headers are set $headers"
    # awk keeps the backslashes of the records (escaped json), unlike read without -r
    HEADERS="$headers" SEPARATOR="$record_separator" awk '{ print ENVIRON["HEADERS"] ENVIRON["SEPARATOR"] $0 }' "$output_final_file" > $tmp_dir/temp_headers_file

    mv $tmp_dir/temp_headers_file $output_final_file
fi

value_str=""
if [[ -n "$forced_value" ]]
then
    value_str=" based on --forced-value "
fi
if [ "$nb_distinct_messages" != "" ] && [ "$nb_distinct_messages" -lt "$nb_generated_messages" ]
then
    value_str="$value_str ($nb_distinct_messages different records, repeated)"
fi

ELAPSED="took: $((($SECONDS / 60) % 60))min $(($SECONDS % 60))sec"

size_limit_to_show=3000
if [ $record_size -gt $size_limit_to_show ]
then
    log "✨ $nb_generated_messages records were generated$value_str (only showing first 1 as record size is $record_size), $ELAPSED"
    log "✨ only showing first $size_limit_to_show characters"
    render_batch 1 1 | tr '\037' '|' | cut -c 1-${size_limit_to_show} | awk "{print \$0 \"...<truncated, only showing first $size_limit_to_show characters, out of $record_size>...\"}"
else
    if (( nb_generated_messages <= 10 ))
    then
        log "✨ $nb_generated_messages records were generated$value_str, $ELAPSED"
        render_batch "$nb_generated_messages" 1 | tr '\037' '|'
    else
        log "✨ $nb_generated_messages records were generated$value_str (only showing first 10), $ELAPSED"
        render_batch 10 1 | tr '\037' '|'
    fi
fi

if [[ -n "$generate_only" ]]
then
  log "🚪 --generate-only is set, exiting now."
  exit 0
fi

if [[ -n "$validate" ]]
then
    log "✔️ --validate is set, validating schema now..."

    if [[ "$environment" == cfk* ]] || [[ "$environment" == "ccloud" ]] || [ "$connect_container" == "" ]
    then
        logerror "❌ --validate needs a running connect container, it is not supported with environment $environment"
        exit 1
    fi

    if [ "$value_schema_type" == "json-schema" ]
    then
        # pinned to a commit: the script is downloaded from a third party repository and executed
        json_type_validator_url="https://raw.githubusercontent.com/conan-goldsmith/Python-Scripts/bd04b0d3ba245d3b891d1a15aca424a27fde6062/json_type_validator.py"
        log "✨ also validating with $json_type_validator_url"
        curl -s -L "$json_type_validator_url" -o "$tmp_dir/json_type_validator.py"
        docker run -i --rm -v "$tmp_dir/json_type_validator.py:/tmp/json_type_validator.py" -v "$value_schema_file:/tmp/schema" python:3.7-slim python /tmp/json_type_validator.py -f /tmp/schema
    fi

    set +e
    tag=$(get_running_cp_tag)
    if [ $? != 0 ] || [ "$tag" == "" ]
    then
        logerror "❌ Could not find current CP version from docker ps"
        exit 1
    fi
    log "🏗 Building jar for schema-validator"
    # built from a copy of the sources: an IDE java extension writes its own classes in target/classes (Eclipse
    # compiler, "Unresolved compilation problem" at runtime) and recreates them as soon as they are deleted,
    # maven would then consider them up to date and package them
    mkdir -p "${root_folder}/scripts/cli/src/schema-validator/target"
    build_java_component_with_retry "schema-validator" docker run -i --rm -e TAG=$tag -v "${root_folder}/scripts/cli/src/schema-validator:/usr/src/schema-validator:ro" -v "$HOME/.m2":/root/.m2 -v "$root_folder/scripts/settings.xml:/tmp/settings.xml" -v "${root_folder}/scripts/cli/src/schema-validator/target:/usr/src/target" maven:3.9.11-eclipse-temurin-17 bash -c "mkdir -p /usr/src/mymaven && cp -r /usr/src/schema-validator/pom.xml /usr/src/schema-validator/src /usr/src/mymaven/ && cd /usr/src/mymaven && mvn -s /tmp/settings.xml -Dkafka.tag=$tag package && cp target/schema-validator-1.0.0-jar-with-dependencies.jar /usr/src/target/"
    set -e

    validator_jar="/tmp/$run_id-schema-validator.jar"
    validator_schema="/tmp/$run_id-schema"
    validator_message="/tmp/$run_id-message.json"
    copy_to_container "${root_folder}/scripts/cli/src/schema-validator/target/schema-validator-1.0.0-jar-with-dependencies.jar" "$connect_container" "$validator_jar"
    copy_to_container "$value_schema_file" "$connect_container" "$validator_schema"
    copy_to_container "$output_value_file" "$connect_container" "$validator_message"
    env_list=""
    for conf in "${validate_config[@]}"
    do
        case "${conf}" in

            "connect.meta.data=false")
                env_list="$env_list -e KAFKA_CONNECT_META_DATA=false"
            ;;

            # avro specifics
            "scrub.invalid.names=true")
                env_list="$env_list -e KAFKA_SCRUB_INVALID_NAMES=true"
            ;;
            "enhanced.avro.schema.support=true")
                env_list="$env_list -e KAFKA_ENHANCED_AVRO_SCHEMA_SUPPORT=true"
            ;;

            # json-schema specifics
            "use.optional.for.nonrequired=true")
                env_list="$env_list -e KAFKA_USE_OPTIONAL_FOR_NONREQUIRED=true"
            ;;
            "ignore.default.for.nullables=true")
                env_list="$env_list -e KAFKA_IGNORE_DEFAULT_FOR_NULLABLES=true"
            ;;
            "generalized.sum.type.support=true")
                env_list="$env_list -e KAFKA_GENERALIZED_SUM_TYPE_SUPPORT=true"
            ;;

            # protobuf specifics
            "enhanced.protobuf.schema.support=true")
                env_list="$env_list -e KAFKA_ENHANCED_PROTOBUF_SCHEMA_SUPPORT=true"
            ;;
            "generate.index.for.unions=false")
                env_list="$env_list -e KAFKA_GENERATE_INDEX_FOR_UNIONS=false"
            ;;
            "int.for.enums=true")
                env_list="$env_list -e KAFKA_INT_FOR_ENUMS=true"
            ;;
            "optional.for.nullables=true")
                env_list="$env_list -e KAFKA_OPTIONAL_FOR_NULLABLES=true"
            ;;
            "generate.struct.for.nulls=true")
                env_list="$env_list -e KAFKA_GENERATE_STRUCT_FOR_NULLS=true"
            ;;
            "wrapper.for.nullables=true")
                env_list="$env_list -e KAFKA_WRAPPER_FOR_NULLABLES=true"
            ;;
            "wrapper.for.raw.primitives=false")
                env_list="$env_list -e KAFKA_WRAPPER_FOR_RAW_PRIMITIVES=false"
            ;;
            *)
                logerror "default (none of above)"
            ;;
        esac
    done

    validator_jvm_args=$(get_tool_jdk_jvm_args "$connect_container")
    docker exec $env_list -e SCHEMA_TYPE=$value_schema_type -e SCHEMA_FILE=$validator_schema -e MESSAGE_FILE=$validator_message $connect_container bash -c "java $validator_jvm_args -jar $validator_jar" > $tmp_dir/result.log
    set +e
    nb=$(grep -c "ERROR" $tmp_dir/result.log)
    if [ $nb -ne 0 ]
    then
        logerror "❌ schema is not valid according to $value_schema_type converter"
        cat $tmp_dir/result.log
        exit 1
    else
        log "👌 schema is valid according to $value_schema_type converter"
    fi
    set -e
fi

exit_if_no_broker_running
set +e
existing_topics=$(playground get-topic-list)
if ! echo "$existing_topics" | grep -qFx "$topic"
then
    log "✨ topic $topic does not exist, it will be created.."
    if [[ -n "$nb_partitions" ]]
    then
        log "--nb-partitions is set, creating topic with $nb_partitions partitions"
    fi
    if ! playground topic create --topic $topic --nb-partitions ${nb_partitions:-1}
    then
        logerror "❌ could not create topic $topic"
        exit 1
    fi
else
    current_nb_partitions=""
    if [[ -n "$nb_partitions" ]]
    then
        # PartitionCount: 3 (kafka-topics), Partition Count: 3 (cfk kafkatopic)
        current_nb_partitions=$(playground topic describe --topic $topic 2>/dev/null | grep -oE 'Partition ?Count: *[0-9]+' | head -1 | grep -oE '[0-9]+')
    fi
    if [[ -n "$nb_partitions" ]] && [ "$current_nb_partitions" == "$nb_partitions" ]
    then
        log "🔢 topic $topic already has $nb_partitions partitions"
    elif [[ -n "$nb_partitions" ]]
    then
        nb=$(playground topic get-number-records -t $topic | tail -1)
        if [ "$nb" == "0" ]
        then
            log "--nb-partitions is set and topic is empty, re-creating it with $nb_partitions partitions..."
            playground topic delete --topic $topic
            if ! playground topic create --topic $topic --nb-partitions $nb_partitions
            then
                logerror "❌ could not create topic $topic"
                exit 1
            fi
        elif [[ ! "$nb" =~ ^[0-9]+$ ]]
        then
            logerror "❌ could not count the records of topic $topic: $nb"
            exit 1
        else
            logerror "--nb-partitions is set, but topic is not empty, delete it first and retry"
            echo "playground topic delete --topic $topic"
            exit 1
        fi
    fi
fi

if [ "$compatibility" != "" ]
then
    playground topic set-schema-compatibility --topic $topic --compatibility $compatibility
fi

# with --transactional-id, the console producer writes to a staging topic with the same number of partitions (same
# partitioning of the keys), and the records are copied to the topic in one transaction at the end
producer_topic="$topic"
if [[ -n "$transactional_id" ]]
then
    producer_topic="_playground-txn-$topic"
    staging_nb_partitions=$(playground topic describe --topic $topic 2>/dev/null | grep -oE 'Partition ?Count: *[0-9]+' | head -1 | grep -oE '[0-9]+')
    log "💱 --transactional-id is set: the records are produced to staging topic $producer_topic ($staging_nb_partitions partitions), then copied to topic $topic in one transaction of $transactional_id (--transaction $transaction)"
    if echo "$existing_topics" | grep -qFx "$producer_topic"
    then
        playground topic delete --topic "$producer_topic" > /dev/null 2>&1
    fi
    if ! playground topic create --topic "$producer_topic" --nb-partitions "${staging_nb_partitions:-1}" > /dev/null
    then
        logerror "❌ could not create staging topic $producer_topic"
        exit 1
    fi
    # deleted at exit, with its subjects, whatever happens next
    staging_topic="$producer_topic"
fi

# producer options common to every command: they go after the options of the console producer command
producer_args=()

set -e
SECONDS=0
if [ $nb_messages = -1 ]
then
    log "📤 producing infinite records to topic $topic (--nb-messages is set to -1)"
else
    log "📤 producing $nb_messages records to topic $topic"
fi
sleep_msg=""
if [[ $sleep_time_between_batch -gt 0 ]]
then
    sleep_msg=" with $sleep_time_between_batch seconds between each batch"
fi
if [ $nb_messages -gt $max_nb_messages_per_batch ] || [ $nb_messages = -1 ]
then
    log "✨ it will be done in batches of maximum $max_nb_messages_per_batch records$sleep_msg"

    log "✨ setting $producer_property_name linger.ms=1000 and $producer_property_name batch.size=500000"
    producer_args+=("$producer_property_name" linger.ms=1000 "$producer_property_name" batch.size=500000)
fi

if [ $record_size -ge 1048576 ] && [[ -n "$keep_size_limits" ]]
then
    log "🧱 --keep-size-limits: max.request.size of the producer and max.message.bytes of topic $topic are kept as they are"
    producer_args+=("$producer_property_name" request.timeout.ms=60000)
elif [ $record_size -ge 1048576 ]
then
    # the console producer defaults to request.timeout.ms=1500 (--request-timeout-ms): too short to upload a record of several Mb
    # to a remote cluster (Confluent Cloud), the request times out with 'Disconnected from node N due to timeout'
    log "✨ record-size $record_size is greater than 1Mb (1048576), setting $producer_property_name max.request.size=$((record_size + 1000)), $producer_property_name buffer.memory=67108864 and $producer_property_name request.timeout.ms=60000"
    producer_args+=("$producer_property_name" "max.request.size=$((record_size + 1000))" "$producer_property_name" buffer.memory=67108864 "$producer_property_name" request.timeout.ms=60000)
    log "✨ topic $topic max.message.bytes is also set to $((record_size + 1000))"
    playground topic alter --topic $topic --add-config max.message.bytes=$((record_size + 1000))
    if [ "$producer_topic" != "$topic" ]
    then
        playground topic alter --topic "$producer_topic" --add-config max.message.bytes=$((record_size + 1000)) > /dev/null
    fi
fi

for producer_prop in "${producer_property[@]}"
do
    producer_args+=("$producer_property_name" "$producer_prop")
done

if [ ${#producer_args[@]} -ne 0 ]
then
    log "⚙️  following producer properties will be used: ${producer_args[*]}"
fi

if [[ -n "$compression_codec" ]]
then
    log "🤐 --compression-codec $compression_codec will be used"
    producer_args+=(--compression-codec "$compression_codec")
fi

if [[ -n "$tombstone" ]]
then
    log "🧟 Sending tombstone(s)"
    producer_args+=("$property_name" null.marker=NULL)
fi

if [ "$throughput" -gt 0 ]
then
    log "🐢 --throughput is set, sending at most $throughput records per second"
fi

if [[ -n "$tombstone" ]]
then
    switch_schema_type="${key_schema_type}"
else
    switch_schema_type="${value_schema_type}"
fi

is_schema_producer=1
case "${switch_schema_type}" in
    json|sql|raw|datagen)
        is_schema_producer=0
    ;;
esac

is_schema_key=0
case "${key_schema_type}" in
    avro|json-schema|protobuf)
        is_schema_key=1
    ;;
esac

if [ $is_schema_key = 1 ]
then
    producer_schema_type="$key_schema_type"
else
    producer_schema_type="$value_schema_type"
fi

if [[ "$environment" == "ccloud" ]]
then
    # the console producer runs in the image itself
    tool_jdk_jvm_args=$(get_tool_jdk_jvm_args "")
else
    tool_jdk_jvm_args=$(get_tool_jdk_jvm_args "$container")
fi
tool_jvm_args="$tool_jvm_args${tool_jdk_jvm_args:+ $tool_jdk_jvm_args}"
tool_env=(env "KAFKA_LOG4J_OPTS=$tool_jvm_args" "SCHEMA_REGISTRY_LOG4J_OPTS=$tool_jvm_args")
for tool_env_var in "${tool_env_vars[@]}"
do
    if [[ "$tool_env_var" != *=* ]]
    then
        logerror "❌ --env $tool_env_var: expected NAME=value"
        exit 1
    fi
    tool_env+=("$tool_env_var")
done

# build the console producer command once, as an array: values with spaces (sasl.jaas.config,
# --producer-property) are kept as one argument, and --verbose prints exactly what runs
producer_cmd=()
if [[ "$environment" == "ccloud" ]]
then
    if [ $is_schema_producer = 1 ]
    then
        # the schema files are read from the temporary folder of this run, so that concurrent runs don't overwrite each other.
        # $tmp_dir is 0700 (mktemp -d): on Linux the appuser of the image can't read it, so the schemas are copied to a
        # world-readable sub-folder, and only that one is mounted
        schema_folder="/tmp/pg-schemas"
        host_schema_folder="$tmp_dir/schemas"
        mkdir -p "$host_schema_folder"
        for schema_to_copy in "$key_schema_file" "$value_schema_file"
        do
            if [ -f "$schema_to_copy" ]
            then
                cp "$schema_to_copy" "$host_schema_folder/"
            fi
        done
        chmod -R a+rX "$host_schema_folder"
        key_schema_path="$schema_folder/$(basename "$key_schema_file")"
        value_schema_path="$schema_folder/$(basename "$value_schema_file")"
        producer_cmd=(docker run -i --rm -v "$host_schema_folder:$schema_folder" "${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG}" "${tool_env[@]}" "kafka-${producer_schema_type}-console-producer" "$parameter_for_list_broker" "$BOOTSTRAP_SERVERS" "$producer_property_name" ssl.endpoint.identification.algorithm=https "$producer_property_name" sasl.mechanism=PLAIN "$producer_property_name" security.protocol=SASL_SSL "$producer_property_name" "sasl.jaas.config=$SASL_JAAS_CONFIG" "$property_name" basic.auth.credentials.source=USER_INFO "$property_name" "schema.registry.basic.auth.user.info=$SCHEMA_REGISTRY_BASIC_AUTH_USER_INFO" "$property_name" "schema.registry.url=$SCHEMA_REGISTRY_URL")
    else
        producer_cmd=(docker run -i --rm -v "$KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/ak-tools-ccloud.delta:/tmp/configuration/ccloud.properties" "${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG}" "${tool_env[@]}" kafka-console-producer "$parameter_for_list_broker" "$BOOTSTRAP_SERVERS" "$producer_config_name" /tmp/configuration/ccloud.properties)
    fi
else
    if [[ "$environment" == cfk* ]]
    then
        producer_cmd=(kubectl -n confluent exec -i connect-0 --)
    else
        producer_cmd=(docker exec -e KAFKA_DEBUG= -i "$container")
    fi

    if [ $is_schema_producer = 1 ]
    then
        # 🧠 remove SLF4J traces from topic produce #6254
        if [[ "$environment" == cfk* ]]
        then
            playground --output-level ERROR container exec --command "rm -f /usr/share/java/schema-registry/slf4j-reload4j-1.7.36.jar > /dev/null 2>&1"
        else
            playground --output-level ERROR container exec -c "$container" --command "rm -f /usr/share/java/schema-registry/slf4j-reload4j-1.7.36.jar > /dev/null 2>&1" --root
        fi
        # per run: in batch mode, each batch starts a console producer that reads them again
        key_schema_path="/tmp/$run_id-key_schema"
        value_schema_path="/tmp/$run_id-value_schema"
        schema_container="$container"
        if [[ "$environment" == cfk* ]]
        then
            schema_container="connect-0"
        fi
        if [ -f $key_schema_file ]
        then
            copy_to_container "$key_schema_file" "$schema_container" "$key_schema_path"
        fi
        if [ -f $value_schema_file ]
        then
            copy_to_container "$value_schema_file" "$schema_container" "$value_schema_path"
        fi
        producer_cmd+=("${tool_env[@]}" "kafka-${producer_schema_type}-console-producer" "$parameter_for_list_broker" "${bootstrap_server_override:-$bootstrap_server}" "$property_name" "schema.registry.url=$sr_url_cli")
    else
        producer_cmd+=("${tool_env[@]}" kafka-console-producer "$parameter_for_list_broker" "${bootstrap_server_override:-$bootstrap_server}")
    fi
fi

producer_cmd+=(--topic "$producer_topic")

# $security only holds options without spaces
read -r -a security_args <<< "$security"
producer_cmd+=("${security_args[@]}")

if [ $is_schema_producer = 1 ]
then
    if [[ -n "$tombstone" ]]
    then
        # no value schema with --tombstone (the values are null), but the reader needs one: the key schema has the
        # right format, and a null value is never serialized
        producer_cmd+=("$property_name" "value.schema.file=$key_schema_path")
    else
        producer_cmd+=("$property_name" "value.schema.file=$value_schema_path")
    fi
fi

if [[ -n "$key" ]]
then
    producer_cmd+=("$property_name" parse.key=true "$property_name" "key.separator=$record_separator")
    if [ $is_schema_producer = 1 ]
    then
        if [ $is_schema_key = 1 ]
        then
            producer_cmd+=("$property_name" "key.schema.file=$key_schema_path")
        else
            producer_cmd+=("$property_name" key.serializer=org.apache.kafka.common.serialization.StringSerializer)
        fi
    fi
fi

if [[ -n "$headers" ]]
then
    producer_cmd+=("$property_name" parse.headers=true "$property_name" "headers.delimiter=$record_separator" "$property_name" "headers.separator=," "$property_name" "headers.key.separator=:")
fi

if [ $is_schema_producer = 1 ]
then
    if [[ -n "$value_schema_id" ]]
    then
        log "🔰 --value-schema-id is set: adding $property_name value.schema.id=$value_schema_id $property_name auto.register=false $property_name use.latest.version=true"
        producer_cmd+=("$property_name" "value.schema.id=$value_schema_id" "$property_name" auto.register=false "$property_name" use.latest.version=true)
    fi
    if [[ -n "$value_refs" ]] && [[ ! -n "$tombstone" ]]
    then
        producer_cmd+=("$property_name" "value.refs=$value_refs")
    fi
    if [[ -n "$key_subject_name_strategy" ]]
    then
        producer_cmd+=("$property_name" "key.subject.name.strategy=io.confluent.kafka.serializers.subject.$key_subject_name_strategy")
    fi
    if [[ -n "$value_subject_name_strategy" ]]
    then
        producer_cmd+=("$property_name" "value.subject.name.strategy=io.confluent.kafka.serializers.subject.$value_subject_name_strategy")
    fi
    if [ "${value_schema_type}" == "avro" ]
    then
        producer_cmd+=("$property_name" avro.use.logical.type.converters=true)
    fi
    if [[ -n "$schema_id_in_header" ]]
    then
        log "🎯 Setting schema ID in kafka header"
        producer_cmd+=("$property_name" value.schema.id.serializer=io.confluent.kafka.serializers.schema.id.HeaderSchemaIdSerializer)
    fi
    for property in "${serializer_property[@]}"
    do
        producer_cmd+=("$property_name" "$property")
    done
elif [ ${#serializer_property[@]} -gt 0 ]
then
    logwarn "⚠️ --serializer-property is ignored: the records are not sent with a schema (avro, json-schema, protobuf)"
fi

producer_cmd+=("${producer_args[@]}")

# passes the records of a batch to the producer, $1 being the number of records sent before this batch:
# - counted, so that the number of records sent is right when the batch is interrupted with ctrl-c
# - with --throughput, throttled, and the progress is logged every 10 seconds as a batch can last hours
#   (300000 records at 10 records/s)
# - with --duration ($deadline, epoch seconds) or a --stop of a background producer ($stop_file), it stops passing
#   records: the console producer gets the end of its input, sends what it has and exits
# - for a background producer, the records sent so far are written to $progress_file every second (--status)
function pass_records() {
    rm -f "$tmp_dir/nb_records_passed"
    PG_LOG_LEVEL="$PG_LOG_LEVEL" COUNT_FILE="$tmp_dir/nb_records_passed" DEADLINE="${deadline:-0}" STOP_FILE="$stop_file" PROGRESS_FILE="$progress_file" perl -MTime::HiRes=time,sleep -MPOSIX=strftime -e '
        my ($rate, $sent_before) = @ARGV;
        $| = $rate > 0;
        my $start = time;
        my $last_progress = $start;
        my $i = 0;
        my $quiet = ($ENV{PG_LOG_LEVEL} // "") =~ /^(WARN|ERROR)$/;
        my ($deadline, $stop_file, $progress_file) = ($ENV{DEADLINE}, $ENV{STOP_FILE}, $ENV{PROGRESS_FILE});
        my $watch = $deadline > 0 || $stop_file ne "" || $progress_file ne "";
        my $next_check = 0;
        sub save_count {
            if (open(my $fh, ">", $ENV{COUNT_FILE})) { print $fh $i; close($fh); }
        }
        sub save_progress {
            return if $progress_file eq "";
            if (open(my $fh, ">", "$progress_file.tmp")) { print $fh $sent_before + $i; close($fh); rename("$progress_file.tmp", $progress_file); }
        }
        $SIG{INT} = $SIG{TERM} = $SIG{PIPE} = sub { save_count(); save_progress(); exit 0; };
        while (my $line = <STDIN>) {
            if ($watch) {
                my $t = time;
                # the deadline on every record (nothing is throttled past it), the stop file once a second
                if ($deadline > 0 && $t >= $deadline) {
                    save_count(); save_progress(); exit 0;
                }
                if ($t >= $next_check) {
                    if ($stop_file ne "" && -e $stop_file) {
                        save_count(); save_progress(); exit 0;
                    }
                    save_progress();
                    $next_check = $t + 1;
                }
            }
            print $line;
            $i++;
            next if $rate <= 0;
            my $now = time;
            if (!$quiet && $now - $last_progress >= 10) {
                printf STDERR "\033[0;33m%s ℹ️ 💯 %d records sent so far...\033[0m\n", strftime("%H:%M:%S", localtime), $sent_before + $i;
                $last_progress = $now;
            }
            my $wait = $start + $i / $rate - $now;
            # not past the end of --duration: a low rate would otherwise end it up to 1/rate seconds late
            if ($deadline > 0 && $wait > $deadline - $now) {
                sleep($deadline - $now) if $deadline > $now;
                save_count(); save_progress(); exit 0;
            }
            sleep($wait) if $wait > 0;
        }
        save_count();
        save_progress();' "$throughput" "$1"
}

# the records are sent by produce_records: in the foreground, or with --background in a subshell detached from the
# terminal, that owns the cleanup of the temporary files from then on
deadline=0
stop_file=""
progress_file=""
end_reason=""
function produce_records() {
if [ "$duration_seconds" -gt 0 ]
then
    deadline=$(( $(date +%s) + duration_seconds ))
    log "⏱️ --duration $duration: producing until $(date -r "$deadline" '+%H:%M:%S' 2> /dev/null || date -d "@$deadline" '+%H:%M:%S')"
fi
interrupted=0
function handle_signal {
  echo "Stopping..."
  stop=1
  interrupted=1
}
# Set the signal handler
trap handle_signal SIGINT

nb_messages_sent=0
nb_messages_to_send=0
producer_failed=0
producer_rc=0
stop=0
should_stop=0
while [ $stop != 1 ]
do
    if { [ "$deadline" -gt 0 ] && [ "$(date +%s)" -ge "$deadline" ]; } || { [[ -n "$stop_file" ]] && [ -f "$stop_file" ]; }
    then
        stop=1
        continue
    fi
    if [ $nb_messages -eq -1 ]
    then
        nb_messages_to_send=$nb_generated_messages
    elif [ $((nb_messages_sent + nb_generated_messages)) -le $nb_messages ]
    then
        nb_messages_to_send=$nb_generated_messages
    else
        nb_messages_to_send=$((nb_messages - nb_messages_sent))
        should_stop=1
    fi
    if [ $nb_messages_to_send -eq 0 ]
    then
        stop=1
        continue
    fi
    if [ $nb_messages -gt $max_nb_messages_per_batch ] || [ $nb_messages = -1 ]
    then
        if [ $nb_messages -eq -1 ]
        then
            log "📤 producing a batch of $nb_messages_to_send records to topic $topic (press ctrl-c to stop)"
            log "💯 $nb_messages_sent records sent so far..."
        else
            log "📤 producing a batch of $nb_messages_to_send records to topic $topic"
            log "💯 $nb_messages_sent/$nb_messages records sent so far..."
        fi
    fi

    if [[ -n "$verbose" ]]
    then
        render_batch "$nb_messages_to_send" "$((nb_messages_sent + 1))" > "$tmp_dir/verbose_input_file.txt"
        log "🐞 CLI command used to produce data (the input file is deleted at the end, unless PG_VERBOSE_MODE is set)"
        echo "cat $tmp_dir/verbose_input_file.txt | $(printf '%q ' "${producer_cmd[@]}")"
    fi

    # the stderr of the producer is shown as it comes and kept: a record it could not send (RecordTooLargeException,
    # authorization…) is only logged by the console producer, which still exits 0
    # its exit code is saved in a file: without pipefail, the status of the pipeline is the one of tee, and a producer
    # that dies (SerializationException, schema refused by the registry, bad --producer-property) would go unnoticed.
    # '|| rc=$?': a helper can leave set -e on, which would end the group before the exit code is saved
    rm -f "$tmp_dir/producer_rc"
    render_batch "$nb_messages_to_send" "$((nb_messages_sent + 1))" | pass_records "$nb_messages_sent" | { { rc=0; "${producer_cmd[@]}" 2>&1 1>&3 3>&- || rc=$?; echo $rc > "$tmp_dir/producer_rc"; } | tee -a "$tmp_dir/producer_stderr" >&2; } 3>&1
    producer_rc=$(cat "$tmp_dir/producer_rc" 2>/dev/null || echo 0)
    if [ "$producer_rc" != "0" ] && [ $interrupted != 1 ]
    then
        producer_failed=1
        stop=1
    fi

    # Increment the number of sent messages: the records actually passed to the producer, fewer than
    # $nb_messages_to_send when the batch was interrupted
    if [ -s "$tmp_dir/nb_records_passed" ]
    then
        nb_messages_to_send=$(cat "$tmp_dir/nb_records_passed")
    fi
    nb_messages_sent=$((nb_messages_sent + nb_messages_to_send))

    if [ $nb_messages != -1 ] && { [ $should_stop -eq 1 ] || [ $nb_messages_sent -ge $nb_messages ]; }
    then
        stop=1
    fi
    if [[ $sleep_time_between_batch -gt 0 ]] && [ $stop != 1 ]
    then
        sleep $sleep_time_between_batch
    fi
done
ELAPSED="took: $((($SECONDS / 60) % 60))min $(($SECONDS % 60))sec"
if [[ -n "$stop_file" ]] && [ -f "$stop_file" ]
then
    end_reason=" (stopped with --stop)"
elif [ "$deadline" -gt 0 ] && [ "$(date +%s)" -ge "$deadline" ] && { [ $nb_messages = -1 ] || [ $nb_messages_sent -lt $nb_messages ]; }
then
    end_reason=" (end of --duration $duration)"
fi
if [ $interrupted = 1 ]
then
    log "📤 produced $nb_messages_sent records to topic $topic (interrupted with ctrl-c, the last ones may not have been sent), $ELAPSED"
elif [ $producer_failed = 1 ]
then
    # the root cause (the last "Caused by:"): the first exception is often a wrapper whose message is the whole schema
    # ("SerializationException: Error registering Avro schema{…}", the refusal of Schema Registry is its cause)
    first_error=$(grep -E "^Caused by: " "$tmp_dir/producer_stderr" 2>/dev/null | tail -1 | sed -E 's/^Caused by: //' || true)
    [[ -z "$first_error" ]] && first_error=$(grep -m1 -E "^([a-zA-Z_$][a-zA-Z0-9_$.]*(Exception|Error)|Caused by|ERROR)( |:|$)" "$tmp_dir/producer_stderr" 2>/dev/null || true)
    logerror "❌ the console producer failed (exit code $producer_rc) while producing to topic $topic${first_error:+: ${first_error:0:500}}"
    if [[ "$first_error" == *"incompatible with an earlier schema"* ]]
    then
        subject=$(echo "$first_error" | grep -o -E 'for subject "[^"]+"' | head -1 | sed -E 's/for subject "([^"]+)"/\1/')
        log "🎓 why it is refused, field by field: playground schema check-compatibility --subject ${subject:-<subject>} < <new schema file>"
    fi
    exit 1
else
    nb_send_errors=0
    if [ -f "$tmp_dir/producer_stderr" ]
    then
        nb_send_errors=$(grep -c "Error when sending message" "$tmp_dir/producer_stderr" || true)
    fi
    if [ "$nb_send_errors" -gt 0 ]
    then
        # the exception of the first record that failed, logged just after "Error when sending message": not the first
        # exception of the output, which is often a WARN the producer recovered from (a stopped broker it could not
        # reconnect to: "UnknownHostException: broker3", while the records failed with NotEnoughReplicasException)
        first_send_error=$(awk '/Error when sending message/ { f = 1; next } f && /^[a-z][a-zA-Z0-9_.]*(Exception|Error):/ { print; exit }' "$tmp_dir/producer_stderr" || true)
        [[ -z "$first_send_error" ]] && first_send_error=$(grep -m1 -E "^[a-z][a-zA-Z0-9_.]*(Exception|Error):" "$tmp_dir/producer_stderr" || true)
        logerror "❌ $nb_send_errors record(s) could not be sent to topic $topic${first_send_error:+: $first_send_error}"
        # a record too large: the producer refuses it (max.request.size), or the broker (max.message.bytes of the topic)
        if [[ "$first_send_error" == *"which is the value of the max.request.size configuration"* ]]
        then
            logerror "   🎓 the producer refused it before sending: raise its max.request.size (--producer-property max.request.size=<bytes>, and buffer.memory if the record is larger than it). The broker checks the record next, against max.message.bytes of the topic"
        elif [[ "$first_send_error" == *"larger than the max message size the server will accept"* ]]
        then
            topic_max=$(playground topic describe --topic "$topic" 2>/dev/null | grep -o -E "max\.message\.bytes=[0-9]+" | head -1 | cut -d= -f2)
            logerror "   🎓 the broker refused it: larger than max.message.bytes of topic $topic (${topic_max:-not set on the topic: message.max.bytes of the brokers, 1048588 by default}). playground topic alter --topic $topic --add-config max.message.bytes=<bytes>; the consumers and the followers fetch it anyway (max.partition.fetch.bytes and replica.fetch.max.bytes are not hard limits)"
        fi
        exit 1
    fi
    log "📤 produced $nb_messages_sent records to topic $topic$end_reason, $ELAPSED"
fi
# a client quota of the brokers slowed the producer down: nothing fails, it only takes longer
if [ -f "$tmp_dir/producer_stderr" ] && [ $interrupted != 1 ]
then
    nb_throttled=$(grep -c -E "Connection to node -?[0-9]+ .*is throttled for [0-9]+ ms" "$tmp_dir/producer_stderr" || true)
    if [ "${nb_throttled:-0}" -gt 0 ]
    then
        throttled_client=$(grep -m1 -o -E "\[Producer clientId=[^]]+\] Connection to node" "$tmp_dir/producer_stderr" | sed -E 's/\[Producer clientId=([^]]+)\].*/\1/')
        logwarn "🚥 the brokers throttled the producer${throttled_client:+ $throttled_client} $nb_throttled time(s): it is over a client quota (playground quota get${throttled_client:+ --client-id $throttled_client})"
    fi
fi

if [[ -n "$transactional_id" ]] && [ $interrupted = 1 ]
then
    logwarn "💱 interrupted with ctrl-c: the records of staging topic $producer_topic are not copied to topic $topic, nothing was committed"
elif [[ -n "$transactional_id" ]]
then
    rc=0
    # the schemas were registered under the subjects of the staging topic: same schema, same id, under the subjects of the topic
    for side in key value
    do
        strategy="$key_subject_name_strategy"
        [ "$side" == "value" ] && strategy="$value_subject_name_strategy"
        if [[ -n "$strategy" ]] && [ "$strategy" != "TopicNameStrategy" ]
        then
            continue
        fi
        latest=$(curl -s $sr_security "$sr_url/subjects/${producer_topic}-${side}/versions/latest" 2>/dev/null || true)
        if ! echo "$latest" | jq -e '.schema' > /dev/null 2>&1
        then
            continue
        fi
        body=$(echo "$latest" | jq -c '{schema, schemaType: (.schemaType // "AVRO"), references: (.references // [])}')
        registered=$(curl -s $sr_security -X POST -H "Content-Type: application/vnd.schemaregistry.v1+json" --data "$body" "$sr_url/subjects/${topic}-${side}/versions" 2>/dev/null || true)
        if ! echo "$registered" | jq -e '.id' > /dev/null 2>&1
        then
            logerror "❌ could not register the $side schema under subject ${topic}-${side}: $registered"
            rc=1
        fi
    done
    if [ $rc -eq 0 ]
    then
        log "💱 copying the records to topic $topic in a transaction of $transactional_id"
        run_transactional_copier "$producer_topic" "$topic" "$transactional_id" "$transaction" "$transaction_timeout" || rc=$?
    fi
    playground topic delete --topic "$producer_topic" > /dev/null 2>&1 || true
    staging_topic=""
    if [ $rc -ne 0 ]
    then
        exit 1
    fi
    if [ "$transaction" == "open" ]
    then
        log "🎓 read_committed consumers of $topic don't read past it until the coordinator aborts it after ${transaction_timeout} ms: see it with playground broker transactions describe-producers --topic $topic"
    fi
fi

if [[ -n "$consume" ]]
then
    log "📥 --consume is set, consuming topic $topic"
    playground topic consume --topic $topic --min-expected-messages $nb_messages_sent --timeout 60
fi
}

if [[ -z "$background" ]]
then
    produce_records
    exit 0
fi

mkdir -p "$background_dir"
background_id="$topic-$(date +%Y%m%d-%H%M%S)-$$"
background_log="$background_dir/$background_id.log"
stop_file="$background_dir/$background_id.stop"
progress_file="$background_dir/$background_id.progress"
rm -f "$stop_file"
echo 0 > "$progress_file"
{
    echo "topic=$topic"
    echo "rate=$( [ "$throughput" -gt 0 ] && echo "$throughput")"
    echo "duration=$duration"
    echo "nb_messages=$nb_messages"
    echo "started=$(date '+%Y-%m-%d %H:%M:%S')"
    echo "root_folder=$root_folder"
} > "$background_dir/$background_id.info"
# HUP ignored: closing the terminal doesn't stop it; stdin closed, output to the log; the exit code is saved for --stop
(
    trap '' HUP
    trap 'echo $? > "$background_dir/$background_id.rc"; produce_cleanup' EXIT
    produce_records
) < /dev/null > "$background_log" 2>&1 &
background_pid=$!
echo "$background_pid" > "$background_dir/$background_id.pid"
# the subshell cleans up the temporary files when it ends, not this process
background_started=1
log "🌙 producing in the background to topic $topic (pid $background_pid, id $background_id)"
log "   📄 log:     tail -f $background_log"
log "   🔎 status:  playground topic produce --topic $topic --status"
log "   🛑 stop:    playground topic produce --topic $topic --stop"

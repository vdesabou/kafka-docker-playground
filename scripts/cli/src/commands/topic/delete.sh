topic_pattern="${args[--topic]}"
verbose="${args[--verbose]}"
skip_delete_schema="${args[--skip-delete-schema]}"

get_security_broker "--command-config"
get_environment_used

set +e
existing_topics=$(playground get-topic-list)
if echo "$existing_topics" | grep -qFx -- "$topic_pattern"; then
    topics_to_delete="$topic_pattern"
else
    regex_pattern="^(${topic_pattern})$"
    # a regex never matches the internal topics (_schemas, __consumer_offsets, connect-configs…): '.*' deleted them
    # too. Give their exact name to delete one of them
    topics_to_delete=$(playground get-topic-list --skip-internal-topics | grep -E -- "$regex_pattern")
    grep_status=$?
    if [ $grep_status -eq 1 ] && echo "$existing_topics" | grep -qE -- "$regex_pattern"
    then
        logwarn "🫥 --topic $topic_pattern only matches internal topics: they are never deleted with a regex, give the exact name"
    fi

    if [ $grep_status -eq 2 ]; then
        logerror "❌ Invalid regex provided for --topic: $topic_pattern"
        exit 1
    fi

    if [ $grep_status -ne 0 ] || [ -z "$topics_to_delete" ]; then
        log "❌ topic $topic_pattern does not exist and regex does not match any topic !"
        # the subjects can outlive the topic (deleted by a cleanup or by another tool): delete them anyway, otherwise
        # the next producer of this topic with another schema fails with 40901 (incompatible schema)
        if [[ -z "$skip_delete_schema" ]] && [[ "$topic_pattern" =~ ^[a-zA-Z0-9._-]+$ ]]
        then
            for subject in "$topic_pattern-key" "$topic_pattern-value"
            do
                if playground schema get --subject "$subject" > /dev/null 2>&1
                then
                    log "🔰 Delete subject $subject (its topic does not exist)"
                    playground schema delete --subject "$subject" --permanent
                fi
            done
        fi
        exit 0
    fi

    log "✨ --topic is treated as regex. Matching topics:"
    echo "$topics_to_delete"
fi
set -e

if [[ "$environment" == "ccloud" ]]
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
fi

if [[ -n "$skip_delete_schema" ]]
then
    log "🔰 Do not delete subject/schema as --skip-delete-schema is set"
fi

items=($topics_to_delete)
for topic in "${items[@]}"
do
    log "❌ Deleting topic $topic"

    if [[ -n "$verbose" ]]
    then
        log "🐞 CLI command used"
        if [[ "$environment" == "ccloud" ]]
        then
            echo "kafka-topics --delete --topic $topic --bootstrap-server $BOOTSTRAP_SERVERS --command-config /tmp/configuration/ccloud.properties"
        elif [[ "$environment" == cfk* ]]
        then
            echo "kafka-topics --delete --topic $topic --bootstrap-server $bootstrap_server $security (and kubectl -n confluent delete kafkatopic $topic when it has a KafkaTopic resource)"
        else
            echo "kafka-topics --delete --topic $topic --bootstrap-server $bootstrap_server $security"
        fi
    fi

    if [[ "$environment" == "ccloud" ]]
    then
        get_connect_image
        docker run --quiet --rm -v $KAFKA_DOCKER_PLAYGROUND_DIR/.ccloud/ak-tools-ccloud.delta:/tmp/configuration/ccloud.properties ${CP_CONNECT_IMAGE}:${CP_CONNECT_TAG} kafka-topics --delete --topic $topic --bootstrap-server $BOOTSTRAP_SERVERS --command-config /tmp/configuration/ccloud.properties
        forget_ccloud_recorded_topic "$(get_ccloud_kafka_cluster_id)" "$topic"
    elif [[ "$environment" == cfk* ]]
    then
        # the KafkaTopic resource first, if the topic has one (the operator would create the topic again), then the
        # topic itself: most topics (producers, connectors) have no resource
        if kubectl -n confluent get kafkatopic "$topic" > /dev/null 2>&1
        then
            kubectl -n confluent delete kafkatopic "$topic"
        fi
        kubectl -n confluent exec $container -- kafka-topics --delete --topic $topic --bootstrap-server $bootstrap_server $security 2>/dev/null || true
    else
        docker exec $container kafka-topics --delete --topic $topic --bootstrap-server $bootstrap_server $security
    fi

    if [[ -z "$skip_delete_schema" ]]
    then
        if playground schema get --subject "$topic-key" > /dev/null 2>&1
        then
            log "🔰 Delete subject $topic-key"
            playground schema delete --subject "$topic-key" --permanent
        fi

        if playground schema get --subject "$topic-value" > /dev/null 2>&1
        then
            log "🔰 Delete subject $topic-value"
            playground schema delete --subject "$topic-value" --permanent
        fi
    fi
done

# a client still running recreates a deleted topic at once, with the default number of partitions, when the brokers
# have auto.create.topics.enable=true (the default): a consumer subscribed to it (a sink connector), a producer. Say
# it, with the sink connectors that read it
if [[ "$environment" != "ccloud" && "$environment" != cfk* ]] && [ ${#items[@]} -le 5 ]
then
    sleep 5
    back_topics=$(playground get-topic-list 2>/dev/null)
    for topic in "${items[@]}"
    do
        if echo "$back_topics" | grep -qFx -- "$topic"
        then
            readers=""
            if is_container_running connect
            then
                get_connect_url_and_security
                readers=$(curl -s $security "$connect_url/connectors?expand=info" 2>/dev/null | jq -r --arg t "$topic" 'to_entries[] | select(.value.info.type == "sink") | select(((.value.info.config.topics // "") | split(",") | map(gsub("^ +| +$"; "")) | index($t)) != null or ((.value.info.config["topics.regex"] // "") as $r | $r != "" and ($t | test($r)))) | .key' 2>/dev/null | paste -sd, - | sed 's/,/, /g')
            fi
            nb_partitions=$(playground topic describe --topic "$topic" 2>/dev/null | grep -o -E 'PartitionCount: *[0-9]+' | head -1 | grep -o -E '[0-9]+')
            logwarn "⚠️ topic $topic is back${nb_partitions:+ ($nb_partitions partition(s))}: a client still running created it again right after the deletion (auto.create.topics.enable=true on the brokers, the default: the default number of partitions, num.partitions)${readers:+. The sink connector(s) $readers read it}"
            logwarn "   stop them first (playground connector stop --connector <name>: a STOPPED connector has no task, so no consumer), then delete the topic again"
        fi
    done
fi

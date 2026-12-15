connector="${args[--connector]}"
verbose="${args[--verbose]}"

connector_type=$(playground state get run.connector_type)
get_environment_used

if [[ ! -n "$connector" ]]
then
    connector=$(playground get-connector-list)
    if [ "$connector" == "" ]
    then
        log "💤 No $connector_type connector is running !"
        exit 1
    fi
fi

if [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ] || [ "$environment" == "ccloud" ]
then
  get_ccloud_connect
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
  get_security_broker "--command-config"
fi
# get_connect_url_and_security (connect REST API) overwrites $security: kafka-consumer-groups uses the broker one
broker_security="$security"

if [ "$connector_type" != "$CONNECTOR_TYPE_FULLY_MANAGED" ] && [ "$connector_type" != "$CONNECTOR_TYPE_CUSTOM" ]
then
    # one tag per connect worker (connect, connect2, connect3...): get_running_cp_tag keeps the first one
    tag=$(get_running_cp_tag)
    if [ "$tag" == "" ]
    then
        logerror "❌ could not find current CP version from docker ps"
        exit 1
    fi
fi

# returns 1 when the offsets could not be altered: called as 'handle_first_class_offset || ...', so set -e does
# not apply inside it and every failure must be checked explicitly
function handle_first_class_offset() {
    if [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ]
    then

        file=$tmp_dir/offsets-$connector.json
        file_tmp=$tmp_dir/tmp.json

        playground --output-level ERROR connector offsets get --connector $connector > $file || return 1

        # add mandatory name field
        new_json_content=$(cat $file | jq ". + {\"type\": \"PATCH\"}")
        echo "$new_json_content" > $file
        
        jq 'del(.id)' $file > $file_tmp
        cp $file_tmp $file
        jq 'del(.name)' $file > $file_tmp
        cp $file_tmp $file
        jq 'del(.metadata)' $file > $file_tmp
        cp $file_tmp $file

        log "✨ Update the connector offsets as per your needs, save and close the file to continue"
        playground open --file "${file}" --wait || return 1

        handle_ccloud_connect_rest_api "curl -s --request POST -H \"Content-Type: application/json\" --data @$file \"https://api.confluent.cloud/connect/v1/environments/$environment/clusters/$cluster/connectors/$connector/offsets/request\" --header \"authorization: Basic $authorization\"" || return 1
    else
        if ! version_gt $tag "7.5.99"; then
            logerror "❌ command is available since CP 7.6 only"
            return 1
        fi

        get_connect_url_and_security
        # a connector created STOPPED (--initial-state STOPPED, to give it offsets before its first record) stays STOPPED
        initial_state=""
        if handle_onprem_connect_rest_api "curl $security -s \"$connect_url/connectors/$connector/status\"" > /dev/null 2>&1
        then
            initial_state=$(echo "$curl_output" | jq -r '.connector.state // empty' 2>/dev/null)
        fi
        handle_onprem_connect_rest_api "curl $security -s -X GET \"$connect_url/connectors/$connector/offsets\"" || return 1

        file=$tmp_dir/offsets-$connector.json
        echo "$curl_output" | jq . > $file

        if [ "$(jq '.offsets | length' $file 2>/dev/null)" == "0" ]
        then
            # nothing committed yet (new connector): the whole entry has to be written, show its format
            topics=""
            offsets_output="$curl_output"
            if handle_onprem_connect_rest_api "curl $security -s \"$connect_url/connectors/$connector/config\"" > /dev/null 2>&1
            then
                topics=$(echo "$curl_output" | jq -r '.topics // empty' 2>/dev/null | cut -d, -f1 | tr -d ' ')
            fi
            curl_output="$offsets_output"
            logwarn "⚠️ connector $connector has no offset yet: write each entry in full, for example"
            if [ "$type" == "source" ]
            then
                # $type: set by the loop below, from the status of the connector
                echo "   source: {\"offsets\": [{\"partition\": <partition of the connector>, \"offset\": <offset of the connector>}]}"
                echo "   FileStream source: {\"offsets\": [{\"partition\": {\"filename\": \"/tmp/in.txt\"}, \"offset\": {\"position\": 71}}]} (other connectors: see their docs)"
            elif [ -n "$topics" ]
            then
                echo "   sink:   {\"offsets\": [{\"partition\": {\"kafka_topic\": \"$topics\", \"kafka_partition\": 0}, \"offset\": {\"kafka_offset\": 10}}]}"
            else
                echo "   sink:   {\"offsets\": [{\"partition\": {\"kafka_topic\": \"<topic>\", \"kafka_partition\": 0}, \"offset\": {\"kafka_offset\": 10}}]}"
                echo "   source: {\"offsets\": [{\"partition\": <partition of the connector>, \"offset\": <offset of the connector>}]}"
            fi
        fi

        log "✨ Update the connector offsets as per your needs, save and close the file to continue"
        playground open --file "${file}" --wait || return 1

        if [ "$(jq '.offsets | length' $file 2>/dev/null)" == "0" ]
        then
            logwarn "⚠️ no offset in the file: nothing altered"
            return 0
        fi

        if [ "$initial_state" != "STOPPED" ]
        then
            playground connector stop --connector $connector || return 1
        fi

        # always resume the connector, even when the PATCH is refused (invalid offsets, 400): otherwise it stays STOPPED
        patch_ret=0
        handle_onprem_connect_rest_api "curl $security -s -X PATCH -H \"Content-Type: application/json\" --data @$file \"$connect_url/connectors/$connector/offsets\"" || patch_ret=1
        if [ $patch_ret -eq 0 ]
        then
            echo "$curl_output" | jq .
        fi

        if [ "$initial_state" == "STOPPED" ]
        then
            log "🛑 connector $connector was STOPPED before the change: left STOPPED (playground connector resume --connector $connector to start it)"
            if [ $patch_ret -ne 0 ]
            then
                logerror "❌ offsets of connector $connector were not altered"
                return 1
            fi
            return 0
        fi
        if [ "$initial_state" == "PAUSED" ]
        then
            # a connector PAUSED before (for example created with --initial-state PAUSED) goes back to PAUSED, not RUNNING
            log "⏸️ connector $connector was PAUSED before the change: paused again (playground connector resume --connector $connector to start it)"
            playground connector pause --connector $connector || return 1
            if [ $patch_ret -ne 0 ]
            then
                logerror "❌ offsets of connector $connector were not altered (the connector has been paused again)"
                return 1
            fi
            return 0
        fi
        playground connector resume --connector $connector || return 1
        if [ $patch_ret -ne 0 ]
        then
            logerror "❌ offsets of connector $connector were not altered (the connector has been resumed)"
            return 1
        fi
    fi
}

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
if [ -z "$PG_VERBOSE_MODE" ]
then
    trap 'rm -rf $tmp_dir' EXIT
else
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi

failed=0
items=($connector)
length=${#items[@]}
if ((length > 1))
then
    log "✨ --connector flag was not provided, applying command to all connectors"
fi
for connector in "${items[@]}"
do
    maybe_id=""
    if [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ]
    then
        get_ccloud_connect
        handle_ccloud_connect_rest_api "curl -s --request GET \"https://api.confluent.cloud/connect/v1/environments/$environment/clusters/$cluster/connectors/$connector/status\" --header \"authorization: Basic $authorization\""
        connectorId=$(get_ccloud_connector_lcc $connector)
        maybe_id=" ($connectorId)"
    else
        get_connect_url_and_security
        handle_onprem_connect_rest_api "curl -s $security \"$connect_url/connectors/$connector/status\""
    fi

    type=$(echo "$curl_output" | jq -r '.type')
    log "⛏️ Altering offsets for $connector_type connector $connector${maybe_id}"

    if [ "$type" == "source" ]
    then
        ##
        # SOURCE CONNECTOR
        ##
        handle_first_class_offset || { failed=1; continue; }
        if [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ]
        then
            # Confluent Cloud applies the request asynchronously
            sleep 5
            playground connector offsets get-offsets-request-status --connector $connector
            sleep 20
        fi
        playground connector offsets get --connector $connector
    else
        ##
        # SINK CONNECTOR
        ##
        if [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ]
        then
            handle_first_class_offset || { failed=1; continue; }
            sleep 5
            playground connector offsets get-offsets-request-status --connector $connector
            sleep 20
            playground connector offsets get --connector $connector
        else
            if version_gt $tag "7.5.99"
            then
                handle_first_class_offset || { failed=1; continue; }
                playground connector offsets get --connector $connector
            else
                # if [[ -n "$verbose" ]]
                # then
                #     log "🐞 CLI command used"
                #     echo "kafka-consumer-groups --bootstrap-server $bootstrap_server --group $consumer_group --describe $broker_security"
                # fi
                get_environment_used
                if [ "$connector_type" == "$CONNECTOR_TYPE_FULLY_MANAGED" ] || [ "$connector_type" == "$CONNECTOR_TYPE_CUSTOM" ] || [[ "$environment" == "ccloud" ]]
                then
                    logwarn "command is not available with $connector_type $type connector"
                    continue
                else
                    file=$tmp_dir/offsets-$connector.csv
                    # connect-<connector>, or the group set with consumer.override.group.id (read before the connector is deleted)
                    get_connector_consumer_group "$connector"

                    if version_gt $tag "7.4.99"
                    then
                        playground connector stop --connector $connector
                    else
                        playground --output-level ERROR connector show-config --connector $connector > "$tmp_dir/create-$connector-config.sh"
                        playground connector delete --connector $connector
                    fi

                    echo "topic,partition,current-offset" > $file
                    playground --output-level ERROR container exec --container "$container" --command "kafka-consumer-groups --bootstrap-server $bootstrap_server --group $consumer_group $broker_security --export --reset-offsets --to-current --all-topics --dry-run" >> $file

                    log "✨ Update the connector offsets as per your needs, save and close the file to continue"
                    playground open --file "${file}" --wait

                    # remove any empty lines and header
                    grep -v '^$' "$file" > $tmp_dir/tmp && mv $tmp_dir/tmp "$file"
                    grep -v 'current-offset' "$file" > $tmp_dir/tmp && mv $tmp_dir/tmp "$file"

                    playground container cp --source $file --destination $container:/tmp/offsets.csv > /dev/null 2>&1
                    playground --output-level ERROR container exec --container "$container" --command "kafka-consumer-groups --bootstrap-server $bootstrap_server --group $consumer_group $broker_security --reset-offsets --from-file /tmp/offsets.csv --execute"

                    if version_gt $tag "7.4.99"
                    then
                        playground connector resume --connector $connector
                    else
                        bash "$tmp_dir/create-$connector-config.sh"
                    fi
                fi
                playground connector offsets get --connector $connector
            fi
        fi
    fi
done

if [ $failed -ne 0 ]
then
    exit 1
fi

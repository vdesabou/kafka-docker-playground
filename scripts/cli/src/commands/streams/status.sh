eval "containers=(${args[--container]})"
sample="${args[--sample]}"
application_id="${args[--application-id]}"
json="${args[--json]}"
verbose="${args[--verbose]}"
html="${args[--html]}"
output_dir="${args[--output-dir]:-/tmp/playground-streams}"
no_open="${args[--no-open]}"

sample_dir=""
if [[ -n "$sample" ]]
then
    case "$sample" in
        kafka_streams) sample_dir="$root_folder/tools/log-analyzer/samples/kafka-streams" ;;
    esac
    log "🧪 sample $sample: the logs of $sample_dir, not the running containers (no consumer group)"
elif ! docker info > /dev/null 2>&1
then
    logerror "❌ container engine must be running - run 'playground doctor' (or try --sample kafka_streams)"
    exit 1
fi

if [ -z "$sample_dir" ] && [ ${#containers[@]} -eq 0 ]
then
    # the instances of other/kafka-streams
    while IFS= read -r name
    do
        [ -n "$name" ] && containers+=("$name")
    done < <(docker ps -a --format '{{.Names}}' | grep -E '^streams[0-9]*$' | sort)
fi
if [ -z "$sample_dir" ] && [ ${#containers[@]} -eq 0 ]
then
    logerror "❌ no Kafka Streams container found (streams, streams2, streams3...): pass the containers of the instances with --container"
    exit 1
fi


tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
if [ -z "$PG_VERBOSE_MODE" ]
then
    trap 'rm -rf $tmp_dir' EXIT
else
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi

report_args=()
if [ -n "$sample_dir" ]
then
    for file in "$sample_dir"/*.log
    do
        report_args+=("$(basename "$file" .log)=$file")
    done
fi
for container in "${containers[@]}"
do
    status=$(docker inspect -f '{{.State.Status}}' "$container" 2>/dev/null)
    if [ -z "$status" ]
    then
        logerror "❌ container $container does not exist"
        exit 1
    fi
    if [[ -n "$verbose" ]]
    then
        log_verbose_command "docker logs $container"
    fi
    docker logs "$container" > "$tmp_dir/$container.log" 2>&1
    report_args+=("$container=$tmp_dir/$container.log" --container-status "$container=$status")
done
if [[ -n "$application_id" ]]
then
    report_args+=(--application-id "$application_id")
fi

set +e
python3 -I "$root_folder/tools/streams-analyzer/streams_report.py" --json "${report_args[@]}" > "$tmp_dir/report.json"
rc=$?
set -e
if [ $rc -eq 2 ] || [ "$(jq '.applications | length' "$tmp_dir/report.json" 2>/dev/null)" == "0" ]
then
    logerror "❌ no Kafka Streams line found in the logs of ${containers[*]}${sample_dir}${application_id:+ for application.id $application_id}: the Kafka Streams library logs at INFO (org.apache.kafka.streams)"
    exit 1
elif [ $rc -ne 0 ]
then
    logerror "❌ could not analyze the logs of ${containers[*]}"
    exit 1
fi

# the consumer group of each application (group id = application.id): state, members, lag. Not for a sample
groups_json="{}"
[ -n "$sample_dir" ] && apps_for_groups="" || apps_for_groups=$(jq -r '.applications[] | select(.instances | length > 0) | .application_id' "$tmp_dir/report.json")
while IFS= read -r app
do
    [ -z "$app" ] && continue
    set +e
    # < /dev/null: the admin tool runs in docker exec, which would read the rest of the application ids of this loop
    group_type="consumer"
    lag_column=6
    state_output=$(run_kafka_admin_tool kafka-consumer-groups --describe --group "$app" --state 2>&1 < /dev/null)
    if echo "$state_output" | grep -q "is not a consumer group"
    then
        # group.protocol=streams (KIP-1071): a streams group, that kafka-consumer-groups refuses ("Group … is not a consumer
        # group"). kafka-streams-groups: same --state columns, and GROUP TOPIC PARTITION OFFSET-LAG for the offsets
        group_type="streams"
        lag_column=4
        state_output=$(run_kafka_admin_tool kafka-streams-groups --describe --group "$app" --state 2>/dev/null < /dev/null)
        offsets_output=$(run_kafka_admin_tool kafka-streams-groups --describe --group "$app" 2>/dev/null < /dev/null)
    else
        offsets_output=$(run_kafka_admin_tool kafka-consumer-groups --describe --group "$app" 2>/dev/null < /dev/null)
    fi
    set -e
    # GROUP COORDINATOR (ID) ASSIGNMENT-STRATEGY STATE #MEMBERS (ASSIGNOR for a streams group)
    group_state=$(echo "$state_output" | awk -v g="$app" '$1 == g {print $(NF-1); exit}')
    group_members=$(echo "$state_output" | awk -v g="$app" '$1 == g {print $NF; exit}')
    # LAG is the 6th column of a consumer group, OFFSET-LAG the 4th of a streams group, "-" without a committed offset
    group_lag=$(echo "$offsets_output" | awk -v g="$app" -v c="$lag_column" '$1 == g && $c ~ /^[0-9]+$/ {sum += $c; found = 1} END {if (found) print sum}')
    # the source topics of the application and their number of partitions (the internal topics, <application.id>-…,
    # aside): GROUP TOPIC PARTITION …
    source_topics=$(echo "$offsets_output" | awk -v g="$app" '$1 == g && $2 != "" && index($2, g "-") != 1 && $3 ~ /^[0-9]+$/ {seen[$2 " " $3] = 1} END {for (k in seen) {split(k, a, " "); n[a[1]]++} for (t in n) printf "%s=%d\n", t, n[t]}' | sort | jq -R -s 'split("\n") | map(select(length > 0) | split("=") | {(.[0]): (.[1] | tonumber)}) | add // {}')
    groups_json=$(jq --arg app "$app" --arg type "$group_type" --arg state "$group_state" --arg members "$group_members" --arg lag "$group_lag" --argjson topics "$source_topics" \
        '. + {($app): {type: $type, state: (if $state == "" then null else $state end), members: (if $members == "" then null else ($members | tonumber? // $members) end), lag: (if $lag == "" then null else ($lag | tonumber) end), source_topics: $topics}}' <<< "$groups_json")
done <<< "$apps_for_groups"

jq --argjson groups "$groups_json" '.applications |= map(. + {consumer_group: ($groups[.application_id] // null)})' "$tmp_dir/report.json" > "$tmp_dir/report-groups.json"

html_out=""
if [[ -n "$html" ]]
then
    mkdir -p "$output_dir"
    output_dir=$(cd "$output_dir" && pwd)
    html_out="$output_dir/streams-status-$(date '+%Y%m%d-%H%M%S').html"
    if python3 -I "$root_folder/tools/streams-analyzer/streams_report.py" --from-json "$tmp_dir/report-groups.json" --html-out "$html_out"
    then
        jq --arg html "$html_out" '. + {html_report: $html}' "$tmp_dir/report-groups.json" > "$tmp_dir/report-html.json"
        mv "$tmp_dir/report-html.json" "$tmp_dir/report-groups.json"
    else
        logwarn "⚠️ could not write the HTML report"
        html_out=""
    fi
fi

# exit 1 when an instance is not RUNNING, or its container is stopped
not_running=$(jq '[.applications[].instances[] | select(.state != "RUNNING" or ((.container_status // "running") != "running"))] | length' "$tmp_dir/report-groups.json")

if [[ -n "$json" ]]
then
    cat "$tmp_dir/report-groups.json"
else
    # the text view: the JSON written above, printed by the same script
    python3 -I "$root_folder/tools/streams-analyzer/streams_report.py" "${report_args[@]}"
    while IFS=$'\t' read -r app group_type state members lag skipped topics
    do
        group_label="consumer group"
        [ "$group_type" == "streams" ] && group_label="streams group (group.protocol=streams, KIP-1071: playground streams group --application-id $app)"
        if [ "$state" == "null" ]
        then
            log "👥 $group_label $app: not found (the application has not joined the group yet, or it was deleted)"
        else
            lag_text="lag $lag"
            [ "$lag" == "null" ] && lag_text="no committed offset yet"
            [ "$lag" == "0" ] && lag_text="lag 0 🏁"
            log "👥 $group_label $app: $state, $members member(s), $lag_text"
        fi
        if [ "$skipped" == "true" ] && [ "$(jq -r '[.[]] | unique | length' <<< "$topics")" -gt 1 ]
        then
            counts=$(jq -r 'to_entries | map("\(.key): \(.value)") | join(", ")' <<< "$topics")
            logwarn "⚠️ $app reads topics with different partition counts ($counts), and Kafka Streams did not check co-partitioning ('Skipping the repartition topic validation since there are no repartition topics', since 3.2): if the topology joins two of them, only the keys that land in the same partition number in both meet, the other records are lost without any error. Give them the same number of partitions, or repartition() (selectKey) in front of the join"
        fi
    done < <(jq -r '.applications[] | select(.consumer_group != null) | [.application_id, (.consumer_group.type // "consumer"), (.consumer_group.state // "null"), (.consumer_group.members // "null"), (.consumer_group.lag // "null"), (.copartition_check_skipped // false), (.consumer_group.source_topics // {} | tojson)] | @tsv' "$tmp_dir/report-groups.json")
    if [ "$not_running" != "0" ]
    then
        logwarn "⚠️ $not_running instance(s) not RUNNING"
    fi
    if [ -n "$html_out" ]
    then
        open_html_report "$html_out" "$no_open"
    fi
fi

if [ "$not_running" != "0" ]
then
    exit 1
fi

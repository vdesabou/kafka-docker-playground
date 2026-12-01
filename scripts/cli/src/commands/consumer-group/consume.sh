topic="${args[--topic]}"
group="${args[--group]}"
group_protocol="${args[--group-protocol]}"
from_beginning="${args[--from-beginning]}"
max_messages="${args[--max-messages]}"
timeout="${args[--timeout]}"
verbose="${args[--verbose]}"
eval "consumer_property=(${args[--consumer-property]})"

# the option names of the console consumer changed in CP 8.2 (--command-property, --formatter-property)
cp_tag="${CP_CONNECT_TAG:-$(get_running_cp_tag 2>/dev/null)}"
if version_gt "${cp_tag:-8.4.0}" "8.1.99"
then
    formatter_property="--formatter-property"
    consumer_property_name="--command-property"
else
    formatter_property="--property"
    consumer_property_name="--consumer-property"
fi
consume_args=(--topic "$topic" --group "$group" --timeout-ms "$((timeout*1000))"
    "$formatter_property" print.partition=true "$formatter_property" print.offset=true)
protocol="the default protocol of the client"
if [[ -n "$group_protocol" ]]
then
    consume_args+=("$consumer_property_name" "group.protocol=$group_protocol")
    protocol="group.protocol=$group_protocol"
fi
[[ -n "$from_beginning" ]] && consume_args+=(--from-beginning)
if [[ -n "$max_messages" ]]
then
    consume_args+=(--max-messages "$max_messages")
    stop="stops after $max_messages records or $timeout seconds without a record"
else
    stop="stops after $timeout seconds without a record"
fi
for property in "${consumer_property[@]}"
do
    consume_args+=("$consumer_property_name" "$property")
done

log "📥 Member of consumer group $group on topic $topic, $protocol, $stop"
# stdin from /dev/null: several members can run in the background (&) without reading the terminal
# the tool ends with a TimeoutException when --timeout is reached: that is the normal end, not an error
run_kafka_admin_tool kafka-console-consumer "${consume_args[@]}" < /dev/null 2>&1 \
    | grep -v -E "^$|SLF4J|log4j|^WARNING: |Error processing message, terminating consumer process|^org.apache.kafka.common.errors.TimeoutException$"

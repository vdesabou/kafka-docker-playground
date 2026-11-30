topic="${args[--topic]}"
group="${args[--group]}"
release="${args[--release]}"
reject="${args[--reject]}"
max_messages="${args[--max-messages]}"
timeout="${args[--timeout]}"
verbose="${args[--verbose]}"
eval "consumer_property=(${args[--consumer-property]})"

consume_args=(--topic "$topic" --group "$group" --timeout-ms "$((timeout*1000))"
    --formatter-property print.offset=true --formatter-property print.delivery=true)
mode="accepting every record"
if [[ -n "$release" ]]
then
    consume_args+=(--release)
    mode="releasing every record"
elif [[ -n "$reject" ]]
then
    consume_args+=(--reject)
    mode="rejecting every record"
fi
if [[ -n "$max_messages" ]]
then
    consume_args+=(--max-messages "$max_messages")
    stop="stops after $max_messages records or $timeout seconds without a record"
else
    stop="stops after $timeout seconds without a record"
fi
for property in "${consumer_property[@]}"
do
    consume_args+=(--command-property "$property")
done

log "📥 Share consumer of group $group on topic $topic, $mode, $stop"
# stdin from /dev/null: several consumers can run in the background (&) without reading the terminal
# the tool ends with a TimeoutException when --timeout is reached: that is the normal end, not an error
run_kafka_admin_tool kafka-console-share-consumer "${consume_args[@]}" < /dev/null 2>&1 \
    | grep -v -E "^$|SLF4J|log4j|^WARNING: |Error processing message, terminating consumer process|^org.apache.kafka.common.errors.TimeoutException$"

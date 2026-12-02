containers="${args[--container]}"
open="${args[--open]}"
log="${args[--wait-for-log]}"
grep="${args[--grep]}"
max_wait="${args[--max-wait]}"
previous="${args[--previous]}"
since="${args[--since]}"
tail_lines="${args[--tail]}"
no_follow="${args[--no-follow]}"
errors="${args[--errors]}"
include_warnings="${args[--include-warnings]}"
max_findings="${args[--max-findings]}"
html="${args[--html]}"

get_environment_used

if [[ -n "$tail_lines" ]] && [[ "$tail_lines" != "all" ]] && ! [[ "$tail_lines" =~ ^[0-9]+$ ]]
then
    logerror "❌ --tail must be a number of lines or \"all\", got \"$tail_lines\""
    exit 1
fi

# the digest needs the whole (bounded) log, so it never follows
if [[ -n "$errors" ]]
then
    no_follow=1
fi

# 🤖 agent mode: a followed log never returns, and the agent waits on it forever
if [[ -z "$no_follow" ]] && [[ -z "$log" ]] && [[ -z "$open" ]] && is_agent_session
then
    no_follow=1
    # --since and --grep read their whole window (see below); otherwise the last lines, as in a terminal, not the
    # whole log that a --no-follow into a pipe reads
    if [[ -z "$tail_lines" ]] && [[ -z "$since" ]] && [[ -z "$grep" ]]
    then
        tail_lines="200"
    fi
    logwarn "🤖 agent session: the logs are not followed${tail_lines:+ (last $tail_lines lines)}. Use --errors for a digest, --since, --grep, or --wait-for-log to wait for a line"
fi

if [[ -z "$tail_lines" ]]
then
    # --no-follow into a pipe or a file (a script: | grep, $(...), > file) reads the whole log: with the 200 lines of the
    # terminal default, a line that a script greps after a long log (telemetry on CI) was silently missing
    if [[ -n "$since" ]] || [[ -n "$errors" ]] || { [[ -n "$grep" ]] && [[ -n "$no_follow" ]]; } || { [[ -n "$no_follow" ]] && [ ! -t 1 ]; }
    then
        tail_lines="all"
    else
        tail_lines="200"
    fi
fi

follow_opt=()
if [[ -z "$no_follow" ]]
then
    follow_opt=(-f)
fi

since_opt=()
if [[ -n "$since" ]]
then
    since_opt=(--since "$since")
fi

kubectl_tail="$tail_lines"
if [[ "$kubectl_tail" == "all" ]]
then
    kubectl_tail="-1"
fi

# Convert space-separated string to array
IFS=' ' read -ra container_array <<< "$containers"

# with --html, every distinct record of the digests, for the HTML report (see summarize_log_errors). A records file
# given by the caller (connector diagnose: PG_LOG_DIGEST_RECORDS_FILE, for its own report and next steps) is kept: the
# digests below set PG_LOG_DIGEST_RECORDS_FILE to $records_file, an empty value would drop the records of the caller
records_file="${PG_LOG_DIGEST_RECORDS_FILE:-}"
if [[ -n "$html" ]] && [[ -z "$records_file" ]]
then
    records_file=$(mktemp -t pg-log-records-XXXXXXXXXX)
    trap 'rm -f "$records_file"' EXIT
fi

# Followed logs of several containers are streamed in parallel; otherwise one after the other
run_in_background=""
if [ ${#container_array[@]} -gt 1 ] && [[ -z "$no_follow" ]]
then
    run_in_background=1
fi

for container in "${container_array[@]}"
do
    resolved_container=$(resolve_container_name_for_environment "$container")

    if [[ -n "$errors" ]]
    then
        log "🔥 ERROR/FATAL digest for $container logs${since:+ since $since}"
        if [[ "$environment" == cfk* ]]
        then
            maybe_previous=""
            if [[ -n "$previous" ]]
            then
                maybe_previous="--previous"
            fi
            kubectl -n confluent logs "$resolved_container" --all-containers=true $maybe_previous "${since_opt[@]}" --tail="$kubectl_tail" 2>&1 | PG_LOG_DIGEST_RECORDS_FILE="$records_file" PG_LOG_DIGEST_LABEL="$container" summarize_log_errors "$max_findings" "$include_warnings"
        else
            container_logs "${since_opt[@]}" --tail "$tail_lines" "$resolved_container" 2>&1 | PG_LOG_DIGEST_RECORDS_FILE="$records_file" PG_LOG_DIGEST_LABEL="$container" summarize_log_errors "$max_findings" "$include_warnings"
        fi
        continue
    fi

    if [[ "$environment" == cfk* ]]
    then
        maybe_previous=""
        if [[ -n "$previous" ]]
        then
            maybe_previous="--previous"
        fi
        if [[ -n "$open" ]]
        then
            filename="/tmp/${container}-$(date '+%Y-%m-%d-%H-%M-%S').log"
            kubectl -n confluent logs "$resolved_container" --all-containers=true $maybe_previous > "$filename" 2>&1
            if [ $? -eq 0 ]
            then
                playground open --file "${filename}"
            else
                logerror "❌ failed to get logs using kubectl logs $resolved_container"
            fi
        elif [[ -n "$log" ]]
        then
            cur_wait=0
            log "⌛ Waiting up to $max_wait seconds for message $log to be present in $resolved_container pod logs..."
            while true
            do
                # kubectl fails while an ephemeral container (kubectl debug) is starting, keep retrying
                kubectl -n confluent logs "$resolved_container" --all-containers=true > /tmp/out.txt 2>&1 || true
                if grep "$log" /tmp/out.txt > /dev/null
                then
                    grep "$log" /tmp/out.txt
                    log "The log is there !"
                    break
                fi
                sleep 10
                cur_wait=$(( cur_wait+10 ))
                if [[ "$cur_wait" -gt "$max_wait" ]]
                then
                    logerror "The logs in $resolved_container pod do not show '$log' after $max_wait seconds:"
                    kubectl -n confluent logs "$resolved_container" --all-containers=true --tail=100
                    exit 1
                fi
            done
        elif [[ -n "$grep" ]]
        then
            if [[ -n "$run_in_background" ]]; then
                kubectl -n confluent logs --tail="$kubectl_tail" "${since_opt[@]}" $maybe_previous "${follow_opt[@]}" "$resolved_container" 2>&1 | grep --line-buffered "$grep" | sed "s/^/[$container] /" &
            elif [ ${#container_array[@]} -gt 1 ]; then
                kubectl -n confluent logs --tail="$kubectl_tail" "${since_opt[@]}" $maybe_previous "${follow_opt[@]}" "$resolved_container" 2>&1 | grep --line-buffered "$grep" | sed "s/^/[$container] /"
            else
                kubectl -n confluent logs --tail="$kubectl_tail" "${since_opt[@]}" $maybe_previous "${follow_opt[@]}" "$resolved_container" 2>&1 | grep --line-buffered "$grep"
            fi
        else
            if [[ -n "$run_in_background" ]]; then
                kubectl -n confluent logs --tail="$kubectl_tail" "${since_opt[@]}" $maybe_previous "${follow_opt[@]}" "$resolved_container" 2>&1 | sed "s/^/[$container] /" &
            elif [ ${#container_array[@]} -gt 1 ]; then
                kubectl -n confluent logs --tail="$kubectl_tail" "${since_opt[@]}" $maybe_previous "${follow_opt[@]}" "$resolved_container" 2>&1 | sed "s/^/[$container] /"
            else
                kubectl -n confluent logs --tail="$kubectl_tail" "${since_opt[@]}" $maybe_previous "${follow_opt[@]}" "$resolved_container"
            fi
        fi
        continue
    fi

    if [[ -n "$previous" ]]
    then
        logwarn "--previous is not supported for container logs, only for pod logs"
    fi
    if [[ -n "$open" ]]
    then
        filename="/tmp/${container}-$(date '+%Y-%m-%d-%H-%M-%S').log"
        container_logs "$resolved_container" > "$filename" 2>&1
        if [ $? -eq 0 ]
        then
            playground open --file "${filename}"
        else
            logerror "❌ failed to get logs using container logs $container"
        fi
    elif [[ -n "$log" ]]
    then
        wait_for_log "$log" "$resolved_container" "$max_wait"
    elif [[ -n "$grep" ]]
    then
        if [[ -n "$run_in_background" ]]; then
            # For multiple containers, filter and prefix each stream in parallel.
            container_logs --tail "$tail_lines" "${since_opt[@]}" "${follow_opt[@]}" "$resolved_container" 2>&1 | grep --line-buffered "$grep" | sed "s/^/[$container] /" &
        elif [ ${#container_array[@]} -gt 1 ]; then
            container_logs --tail "$tail_lines" "${since_opt[@]}" "${follow_opt[@]}" "$resolved_container" 2>&1 | grep --line-buffered "$grep" | sed "s/^/[$container] /"
        else
            container_logs --tail "$tail_lines" "${since_opt[@]}" "${follow_opt[@]}" "$resolved_container" 2>&1 | grep --line-buffered "$grep"
        fi
    else
        if [[ -n "$run_in_background" ]]; then
            # Add container prefix to distinguish logs from different containers
            container_logs --tail "$tail_lines" "${since_opt[@]}" "${follow_opt[@]}" "$resolved_container" 2>&1 | sed "s/^/[$container] /" &
        elif [ ${#container_array[@]} -gt 1 ]; then
            container_logs --tail "$tail_lines" "${since_opt[@]}" "${follow_opt[@]}" "$resolved_container" 2>&1 | sed "s/^/[$container] /"
        else
            # For single container, use normal behavior without prefix
            container_logs --tail "$tail_lines" "${since_opt[@]}" "${follow_opt[@]}" "$resolved_container"
        fi
    fi
done

# If multiple containers were followed in parallel, wait for all background processes
if [[ -n "$run_in_background" ]]; then
    wait
fi

if [[ -n "$html" ]]
then
    report_name=$(printf '%s' "${container_array[*]}" | tr -c 'A-Za-z0-9._-' '_')
    write_log_records_report "$records_file" "/tmp/playground-log-reports/${report_name}-errors-$(date '+%Y%m%d-%H%M%S').html" "" \
        --title "${container_array[*]}${since:+ since $since}" --unit container \
        --levels "$([[ -n "$include_warnings" ]] && echo "ERROR/FATAL/WARN" || echo "ERROR/FATAL")" \
        --command "playground container logs --errors"
fi

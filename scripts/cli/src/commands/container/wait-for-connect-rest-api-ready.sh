max_wait="${args[--max-wait]}"

# every curl has --max-time, and the budget is elapsed time ($SECONDS), not loop iterations: a connection that is
# accepted but never answered (podman port forwarder) used to block one curl, and the whole wait, until the test timeout
curl_max_time=10

get_environment_used

if [[ "$environment" == cfk* ]]
then
  connect_pod=$(resolve_container_name_for_environment "connect")
  start_wait=$SECONDS
  while ! kubectl -n confluent exec "$connect_pod" -- curl -s --max-time $curl_max_time http://localhost:8083 > /dev/null 2>&1
  do
    if [[ $(( SECONDS - start_wait )) -gt "$max_wait" ]]
    then
      logerror "❌ the connect REST API is still not ready after $max_wait seconds, see output"
      kubectl -n confluent exec "$connect_pod" -- curl -sS --max-time $curl_max_time -w '\n(HTTP %{http_code})\n' http://localhost:8083 || true
      return 1
    fi
    sleep 1
  done
else
  get_connect_url_and_security
  start_wait=$SECONDS
  # GET /health (KIP-1017) is the real readiness signal: it is served by the herder tick thread, so 200 healthy
  # means startup is done and the thread answers. 404: a worker before Apache Kafka 3.9 / CP 7.9, fall back on
  # /connectors (the root endpoint answers before the herder resources are registered, so it is not usable)
  use_health=1
  # a 404 is also what a worker answers in the second between its REST server binding and its resources being
  # registered: only a 404 that lasts is a worker without the endpoint
  health_404_since=0
  health_404_max=30
  # a worker that answers its REST API but not /health = 200 for a long time: a broker is down (often on purpose, to
  # reproduce a broker problem), the herder cannot finish its tick. The commands that recreate a broker must not wait
  # 300 seconds then fail for it (it was ready as soon as /connectors answered before /health was used)
  health_grace=60
  while true
  do
    if [ $use_health -eq 1 ]
    then
      connect_worker_health_probe "$connect_url" $curl_max_time
      case "$health_code" in
        200) break ;;
        404)
          [ $health_404_since -eq 0 ] && health_404_since=$SECONDS
          if [[ $(( SECONDS - health_404_since )) -gt $health_404_max ]]
          then
            log "🤷 this worker has no GET /health endpoint (before Apache Kafka 3.9 / CP 7.9): waiting on /connectors instead"
            use_health=0
            continue
          fi
        ;;
        *) health_404_since=0 ;;
      esac
      if [[ $(( SECONDS - start_wait )) -ge "$health_grace" ]] && handle_onprem_connect_rest_api "curl $security -s --max-time $curl_max_time \"$connect_url/connectors\"" > /dev/null 2>&1 && echo "$curl_output" | jq -e 'type == "array"' > /dev/null 2>&1
      then
        logwarn "🩺 the connect REST API answers, but GET /health is still not healthy after $health_grace seconds (${health_code} ${health_status:-} ${health_message:-}): a broker down? see playground connect health"
        break
      fi
    else
      if handle_onprem_connect_rest_api "curl $security -s --max-time $curl_max_time \"$connect_url/connectors\"" > /dev/null 2>&1 && echo "$curl_output" | jq -e 'type == "array"' > /dev/null 2>&1
      then
        break
      fi
    fi
    if [[ $(( SECONDS - start_wait )) -gt "$max_wait" ]]
    then
      logerror "❌ the connect REST API is still not ready after $max_wait seconds, see output"
      if [ $use_health -eq 1 ]
      then
        # what the worker says of itself: 503 starting (startup not finished), 500 unhealthy (herder thread blocked),
        # 000 no answer at all. 'playground connect health' explains each of them
        logerror "❌ GET /health: ${health_code} ${health_status:-} ${health_message:-}"
      fi
      # -S -w: show the curl error (for example "Operation timed out") or the HTTP status, not only the body
      eval "curl $security -sS --max-time $curl_max_time -w '\n(HTTP %{http_code})\n' \"$connect_url/connectors\"" 2>&1 || true
      return 1
    fi
    sleep 1
  done
fi

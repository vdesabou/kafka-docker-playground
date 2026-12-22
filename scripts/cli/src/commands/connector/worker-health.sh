# moved to playground connect health: kept for the scripts that call it
health_args=()
[[ -n "${args[--cluster]}" ]] && health_args+=(--cluster "${args[--cluster]}")
[[ -n "${args[--worker]}" ]] && health_args+=(--worker "${args[--worker]}")
[[ -n "${args[--wait-healthy]}" ]] && health_args+=(--wait-healthy)
[[ -n "${args[--max-wait]}" ]] && health_args+=(--max-wait "${args[--max-wait]}")
[[ -n "${args[--json]}" ]] && health_args+=(--json)
# stderr: the output of a script that captures it stays the same
logwarn "⚠️ playground connector worker-health moved to: playground connect health" >&2
playground connect health "${health_args[@]}"

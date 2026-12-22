# moved to playground connect leader: kept for the scripts that call it
logwarn "⚠️ playground connector display-leader-name moved to: playground connect leader" >&2
leader_args=()
[[ -n "${args[--cluster]}" ]] && leader_args+=(--cluster "${args[--cluster]}")
playground connect leader "${leader_args[@]}"

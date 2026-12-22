# moved to playground connect plugins: kept for the scripts that call it
logwarn "⚠️ playground connector plugins moved to: playground connect plugins" >&2
plugins_args=()
[[ -n "${args[--all]}" ]] && plugins_args+=(--all)
[[ -n "${args[--verbose]}" ]] && plugins_args+=(--verbose)
[[ -n "${args[--cluster]}" ]] && plugins_args+=(--cluster "${args[--cluster]}")
playground connect plugins "${plugins_args[@]}"

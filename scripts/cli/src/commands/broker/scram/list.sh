user="${args[--user]}"
verbose="${args[--verbose]}"

entity=$'--entity-type\tusers'
[[ -n "$user" ]] && entity=$'--entity-type\tusers\t--entity-name\t'"$user"
output=$(run_quota_kafka_configs "$entity" --describe) || exit 1

# SCRAM credential configs for user-principal 'client' are SCRAM-SHA-256=iterations=8192, SCRAM-SHA-512=iterations=4096
rows=$(echo "$output" | awk '
    /^SCRAM credential configs for user-principal / {
        u = $0 ; sub(/^SCRAM credential configs for user-principal \x27/, "", u) ; sub(/\x27 are .*/, "", u)
        m = $0 ; sub(/.* are /, "", m) ; gsub(/=iterations=/, " (iterations ", m) ; gsub(/, /, "), ", m)
        print u "\t" m ")"
    }' | sort)

if [[ -z "$rows" ]]
then
    if [[ -n "$user" ]]
    then
        logwarn "⚠️ user $user has no SCRAM credential: a SCRAM client logging in as $user is refused (Authentication failed during authentication due to invalid credentials). playground broker scram set --user $user --mechanism <SCRAM-SHA-256|SCRAM-SHA-512> --password <password>"
    else
        log "🧂 no user has a SCRAM credential"
    fi
    exit 0
fi

log "🧂 SCRAM credentials${user:+ of $user}"
{
    printf 'USER\tMECHANISMS\n'
    printf '%s\n' "$rows"
} | column -t -s $'\t'

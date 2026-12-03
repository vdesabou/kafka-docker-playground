user="${args[--user]}"
verbose="${args[--verbose]}"

entity=$'--entity-type\tusers'
[[ -n "$user" ]] && entity=$'--entity-type\tusers\t--entity-name\t'"$user"
output=$(run_quota_kafka_configs "$entity" --describe) || exit 1

# SCRAM credential configs for user-principal 'client' are SCRAM-SHA-256=iterations=8192, SCRAM-SHA-512=iterations=4096
rows=$(echo "$output" | awk '
    /^SCRAM credential configs for user-principal / {
        u = $0 ; sub(/^SCRAM credential configs for user-principal \x27/, "", u) ; sub(/\x27 are .*/, "", u)
        m = $0 ; sub(/.* are /, "", m)
        # the broker lists the mechanisms in no stable order: sort them (SCRAM-SHA-256 before SCRAM-SHA-512)
        n = split(m, mech, /, /)
        for (i = 2; i <= n; i++) { v = mech[i] ; j = i - 1 ; while (j > 0 && mech[j] > v) { mech[j + 1] = mech[j] ; j-- } ; mech[j + 1] = v }
        out = ""
        for (i = 1; i <= n; i++) { e = mech[i] ; sub(/=iterations=/, " (iterations ", e) ; out = out (i > 1 ? ", " : "") e ")" }
        print u "\t" out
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

feature="${args[--feature]}"
verbose="${args[--verbose]}"

get_environment_used
output=$(run_kafka_admin_subcommand_tool kafka-features describe 2>&1) || true
if ! echo "$output" | grep -q "^Feature:"
then
    logerror "❌ could not describe the features:"
    echo "$output" | grep -v -E "^[[:space:]]+at " | grep -E "Error|Exception" | head -3
    exit 1
fi
rows=$(echo "$output" | grep "^Feature:" | awk '{
    name = $2 ; finalized = "" ; min = "" ; max = ""
    for (i = 3; i <= NF; i++) {
        if ($i == "SupportedMinVersion:") min = $(i+1)
        if ($i == "SupportedMaxVersion:") max = $(i+1)
        if ($i == "FinalizedVersionLevel:") { finalized = $(i+1) ; if ($(i+2) ~ /^[0-9]+$/) finalized = finalized " " $(i+2) }
    }
    printf "%s\t%s\t%s to %s\n", name, finalized, min, max
}')
if [[ -n "$feature" ]]
then
    rows=$(echo "$rows" | awk -F '\t' -v f="$feature" '$1 == f')
    if [[ -z "$rows" ]]
    then
        logerror "❌ unknown feature $feature (playground broker feature get lists them)"
        exit 1
    fi
fi
log "🏷️ Features"
{
    printf 'FEATURE\tFINALIZED\tSUPPORTED\n'
    echo "$rows"
} | column -t -s $'\t'

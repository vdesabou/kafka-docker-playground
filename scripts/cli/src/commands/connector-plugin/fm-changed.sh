since_cc_connect="${args[--since-cc-connect]}"
since_days="${args[--since-days]}"
since_last="${args[--since-last]}"
json="${args[--json]}"
only_examples="${args[--only-examples]}"
force_refresh="${args[--force-refresh]}"

since_days="${since_days:-14}"

# with --json or --only-examples, the logs go to stderr and the result to fd 3
exec 3>&1
if [[ -n "$json" ]] || [[ -n "$only_examples" ]]
then
    exec 1>&2
fi

# GET on the private repository confluentinc/cc-docker-connect: gh when logged in, else curl with GH_TOKEN / GITHUB_TOKEN
if ! fm_cc_connect_auth
then
    exit 1
fi
if ! plugin_list=$(fm_cc_connect_plugin_list)
then
    exit 1
fi
if ! tags_file=$(fm_cc_connect_tags_file "$force_refresh")
then
    exit 1
fi

tags=()
while IFS= read -r t
do
    tags+=("$t")
done < "$tags_file"
nb_tags=${#tags[@]}
to_tag="${tags[$((nb_tags - 1))]}"

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
trap 'rm -rf $tmp_dir' EXIT

# ---------------------------------------------------------------------------------------------------------------------
# the cc-connect version to compare with
# ---------------------------------------------------------------------------------------------------------------------
from_tag=""
recorded=""
if [[ -n "$since_cc_connect" ]]
then
    from_tag="${since_cc_connect#v}"
    if ! grep -qxF "$from_tag" "$tags_file"
    then
        logerror "❌ $from_tag is not a cc-connect version (tags of confluentinc/cc-docker-connect, oldest ${tags[0]}, newest $to_tag)"
        exit 1
    fi
elif [[ -n "$since_last" ]]
then
    recorded=$(playground state get fm.last_cc_connect_version)
    if [[ -z "$recorded" ]]
    then
        logwarn "🆕 no cc-connect version recorded yet (playground state fm.last_cc_connect_version): starting from the last $since_days days"
    elif ! grep -qxF "$recorded" "$tags_file"
    then
        logwarn "🤷 the recorded cc-connect version $recorded is not a tag any more: starting from the last $since_days days"
    else
        from_tag="$recorded"
    fi
fi

if [[ -z "$from_tag" ]]
then
    # the newest cc-connect version that is at least --since-days old (binary search, the dates are cached forever)
    cutoff=$(date -v-${since_days}d +%Y-%m-%d 2>/dev/null || date -d "$since_days days ago" +%Y-%m-%d)
    log "🔎 Looking for the newest cc-connect version of $cutoff or before, among $nb_tags versions (binary search)"
    lo=0
    hi=$((nb_tags - 1))
    found=-1
    while [ $lo -le $hi ]
    do
        mid=$(( (lo + hi) / 2 ))
        mid_date=$(fm_cc_connect_date "${tags[$mid]}")
        if [[ -z "$mid_date" ]] || [[ "$mid_date" > "$cutoff" ]]
        then
            hi=$((mid - 1))
        else
            found=$mid
            lo=$((mid + 1))
        fi
    done
    if [ $found -lt 0 ]
    then
        logwarn "🤷 every cc-connect version is newer than $cutoff: starting from the oldest one, ${tags[0]}"
        found=0
    fi
    from_tag="${tags[$found]}"
fi

from_date=$(fm_cc_connect_date "$from_tag")
to_date=$(fm_cc_connect_date "$to_tag")

if [ "$from_tag" == "$to_tag" ]
then
    log "✅ no new cc-connect version since $from_tag (${from_date:-unknown date}): no fully managed connector changed"
    if [[ -n "$json" ]]
    then
        jq -n --arg from "$from_tag" --arg from_date "$from_date" '{from_cc_connect_version: $from, from_date: $from_date, to_cc_connect_version: $from, to_date: $from_date, connectors: [], examples: [], examples_without_variable: []}' >&3
    fi
    exit 0
fi

# ---------------------------------------------------------------------------------------------------------------------
# the connector versions that changed between the two cc-connect versions
# ---------------------------------------------------------------------------------------------------------------------
if ! from_file=$(fm_cc_connect_cache_versions_file "$from_tag")
then
    logerror "❌ no cc-connect/cache-versions.env in cc-connect $from_tag"
    exit 1
fi
if ! to_file=$(fm_cc_connect_cache_versions_file "$to_tag")
then
    logerror "❌ no cc-connect/cache-versions.env in cc-connect $to_tag"
    exit 1
fi

# VARIABLE<tab>version, first definition wins (same rule as connector-plugin fm-versions), sorted by variable
function fm_normalize_cache_versions () {
    grep -E '^export [A-Za-z0-9_]+=' "$1" \
      | sed 's/^export //' \
      | awk -F'=' '{ v = substr($0, index($0, "=") + 1); if (!seen[$1]++) printf "%s\t%s\n", $1, v }' \
      | sort -t "$(printf '\t')" -k1,1
}
fm_normalize_cache_versions "$from_file" > "$tmp_dir/from.tsv"
fm_normalize_cache_versions "$to_file" > "$tmp_dir/to.tsv"
# VARIABLE|previous version|version, the previous one empty when the variable is new in to_tag (also a change).
# A '|' separator, not a tab: read collapses repeated tabs, and the previous version can be empty
awk -F'\t' '
  NR == FNR { previous[$1] = $2; next }
  !($1 in previous) { printf "%s||%s\n", $1, $2; next }
  previous[$1] != $2 { printf "%s|%s|%s\n", $1, previous[$1], $2 }
' "$tmp_dir/from.tsv" "$tmp_dir/to.tsv" > "$tmp_dir/changes.txt"

# ---------------------------------------------------------------------------------------------------------------------
# which examples use those connectors: VARIABLE<tab>plugin<tab>example
#   plugin  → cache-versions.env variable: third column of the employee plugin list
#   example → plugin: the connector.class of the ccloud/fm-* scripts
# ---------------------------------------------------------------------------------------------------------------------
awk -F'|' 'NF >= 3 && $3 != "" { plugin = $1; sub(/^[^[:space:]]+[[:space:]]+/, "", plugin); print plugin "\t" $3 }' "$plugin_list" > "$tmp_dir/plugin-variable.tsv"

: > "$tmp_dir/map.tsv"
: > "$tmp_dir/examples-without-variable.txt"
cd "$root_folder"
for dir in ccloud/fm-*
do
    if [ ! -d "$dir" ]
    then
        continue
    fi
    nb_variables=0
    for class in $(grep -h -oE '"connector\.class"[[:space:]]*:[[:space:]]*"[^"]*"' "$dir"/*.sh 2>/dev/null | cut -d '"' -f 4 | sort -u)
    do
        variable=$(awk -F'\t' -v p="confluentinc/$class" '$1 == p { print $2; exit }' "$tmp_dir/plugin-variable.tsv")
        if [[ -n "$variable" ]]
        then
            printf '%s\t%s\t%s\n' "$variable" "confluentinc/$class" "$dir" >> "$tmp_dir/map.tsv"
            nb_variables=$((nb_variables + 1))
        fi
    done
    if [ $nb_variables -eq 0 ]
    then
        echo "$dir" >> "$tmp_dir/examples-without-variable.txt"
    fi
done

# the examples of the connectors that changed
: > "$tmp_dir/examples.txt"
while IFS='|' read -r variable previous_version version
do
    awk -F'\t' -v v="$variable" '$1 == v { print $3 }' "$tmp_dir/map.tsv" >> "$tmp_dir/examples.txt"
done < "$tmp_dir/changes.txt"
sort -u "$tmp_dir/examples.txt" -o "$tmp_dir/examples.txt"
examples=$(tr '\n' ' ' < "$tmp_dir/examples.txt" | sed 's/[[:space:]]*$//')

nb_changes=$(grep -c . "$tmp_dir/changes.txt" || true)
nb_examples=$(grep -c . "$tmp_dir/examples.txt" || true)
nb_without_variable=$(grep -c . "$tmp_dir/examples-without-variable.txt" || true)

if [[ -n "$since_last" ]]
then
    playground state set fm.last_cc_connect_version "$to_tag"
    log "📌 cc-connect $to_tag recorded as the last one processed (playground state fm.last_cc_connect_version)"
fi

# ---------------------------------------------------------------------------------------------------------------------
# output
# ---------------------------------------------------------------------------------------------------------------------
if [[ -n "$json" ]]
then
    jq -n \
      --arg from "$from_tag" --arg from_date "$from_date" --arg to "$to_tag" --arg to_date "$to_date" \
      --rawfile changes "$tmp_dir/changes.txt" --rawfile map "$tmp_dir/map.tsv" --rawfile nomap "$tmp_dir/examples-without-variable.txt" '
      def rows($s; $sep): $s | split("\n") | map(select(length > 0) | split($sep));
      rows($map; "\t") as $m |
      (rows($changes; "|") | map(. as $c | {
          variable: $c[0],
          previous_version: (if ($c[1] // "") == "" then null else $c[1] end),
          version: $c[2],
          plugins: ([$m[] | select(.[0] == $c[0]) | .[1]] | unique),
          examples: ([$m[] | select(.[0] == $c[0]) | .[2]] | unique)
      })) as $connectors |
      {
        from_cc_connect_version: $from,
        from_date: $from_date,
        to_cc_connect_version: $to,
        to_date: $to_date,
        connectors: $connectors,
        examples: ([$connectors[].examples[]] | unique),
        examples_without_variable: ($nomap | split("\n") | map(select(length > 0)))
      }' >&3
    exit 0
fi

if [[ -n "$only_examples" ]]
then
    echo "$examples" >&3
    exit 0
fi

log "☁️ $nb_changes fully managed connector version(s) changed between cc-connect $from_tag (${from_date:-unknown date}) and $to_tag (${to_date:-unknown date})"
while IFS='|' read -r variable previous_version version
do
    echo "   $variable: ${previous_version:-not in it} → $version"
    awk -F'\t' -v v="$variable" '$1 == v { print "      " $3 }' "$tmp_dir/map.tsv" | sort -u
done < "$tmp_dir/changes.txt"

if [ "$nb_examples" -eq 0 ]
then
    log "🤷 none of them is used by a ccloud/fm-* example"
else
    log "🧪 $nb_examples example(s) to re-run:"
    echo "$examples"
    log "💡 run them now: playground force-ci \"$examples\""
fi
if [ "$nb_without_variable" -gt 0 ]
then
    logwarn "🙈 $nb_without_variable ccloud/fm-* example(s) have no cache-versions.env variable in the plugin list and are never detected here (they keep the CI calendar rule): $(tr '\n' ' ' < "$tmp_dir/examples-without-variable.txt")"
fi

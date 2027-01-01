test="${args[--test]}"
environment_flag="${args[--environment]}"
podman="${args[--podman]}"
logs="${args[--logs]}"
max_findings="${args[--max-findings]}"
output_dir="${args[--output-dir]}"
no_open="${args[--no-open]}"
json="${args[--json]}"

# --json: one object, status ok | fail | not_tested | not_in_ci | no_badge | unknown | skipped, exit 1 when fail
function print_ci_json () {
    jq -n --arg test "$dir2" --arg environment "$environment" --arg status "$1" --arg url "$2" --arg message "$3" \
        '{test: $test, environment: $environment, status: $status, url: (if $url == "" then null else $url end), message: $message}'
    if [ "$1" == "fail" ]
    then
        exit 1
    fi
    exit 0
}

if [[ -n "$test" ]]
then
    # accept a directory or a script, absolute or relative to the repository
    test="${test#$root_folder/}"
    test="${test%/}"
    if [[ "$test" == *.sh ]]
    then
        test="$(dirname "$test")"
    fi
    if [ ! -d "$root_folder/$test" ]
    then
        logerror "❌ --test $test is not an example directory of $root_folder"
        exit 1
    fi
    dir2="$test"
    environment="plaintext"
else
    test_file=$(get_current_test_file) || exit 1
    get_environment_used

    test_file_directory="$(dirname "${test_file}")"
    base1="${test_file_directory##*/}" # connect-cdc-oracle12-source
    dir1="${test_file_directory%/*}" #connect
    dir2="${dir1##*/}/$base1" # connect/connect-cdc-oracle12-source
fi

if [[ -n "$environment_flag" ]]
then
    environment="$environment_flag"
fi

tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
if [ -z "$PG_VERBOSE_MODE" ]
then
    trap 'rm -rf $tmp_dir' EXIT
else
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi

if [[ "$dir2" == reproduction-models* ]] && [[ -n "$json" ]]
then
    print_ci_json "skipped" "" "reproduction models are not part of the CI matrix"
fi
if [[ "$dir2" == reproduction-models* ]]
then
    exit 0
fi

content_file="$tmp_dir/content.md"
if ! curl -s --fail -o $content_file https://kafka-docker-playground.io/content.md
then
    if [[ -n "$json" ]]
    then
        print_ci_json "unknown" "" "could not download the CI results from https://kafka-docker-playground.io/content.md"
    fi
    logwarn "🤖 CI status: could not download the CI results from https://kafka-docker-playground.io/content.md"
    if [[ ! -n "$logs" ]]
    then
        exit 0
    fi
fi

# the line of this example: it links to its folder, ".../tree/master/<dir>)" (a plain grep of the folder would also
# match connect-testing-smt-filestream-sink for connect-testing-smt)
example_line=$(grep -F "/tree/master/$dir2)" $content_file 2> /dev/null | head -1)

# job / issue url of the badge [![<label>](<image>)](<url>) of the example line, each badge parsed on its own (the
# line holds both the CI and the CI_CFK badges)
function ci_badge_url () {
    grep -oE "\[!\[$1\]\([^)]*\)\]\([^)]*\)" <<< "$example_line" | head -1 | sed -E 's/.*\]\(([^)]*)\)$/\1/'
}

function ci_badge_present () {
    grep -qF "[![$1](" <<< "$example_line"
}

badge_prefix="CI"
label=""
if [[ "$environment" == cfk* ]]
then
    badge_prefix="CI_CFK"
    label="cfk "
    # backward compatible: no CI_CFK badge
    if ! ci_badge_present "CI_CFK ok" && ! ci_badge_present "CI_CFK fail"
    then
        badge_prefix="CI"
        label=""
    fi
fi

if [[ -n "$podman" ]] && [[ ! -n "$logs" ]] && [[ -z "$json" ]]
then
    logwarn "🦭 the published CI status is the one of the docker runs, add --logs to read the podman job"
fi

url=""
if [ -z "$example_line" ]
then
    ci_status="not_in_ci"
    ci_message="$dir2 is not in the CI results (not in the 🚀 test list of ci.yml, or added recently)"
    log_line="🤖 CI status: 🤷‍♂️ $ci_message"
elif ci_badge_present "$badge_prefix ok"
then
    url=$(ci_badge_url "$badge_prefix ok")
    ci_status="ok"
    ci_message="${label}ok"
    log_line="🤖 CI status: 🟢 ${label}ok${url:+, 🔗 test url: $url}"
elif ci_badge_present "$badge_prefix fail"
then
    url=$(ci_badge_url "$badge_prefix fail")
    ci_status="fail"
    ci_message="${label}fail"
    log_line="🤖 CI status: 🔴 ${label}fail${url:+, 🐛 github issue: $url}"
elif grep -qF "[not tested]" <<< "$example_line"
then
    ci_status="not_tested"
    ci_message="not tested"
    log_line="🤖 CI status: 🤷‍♂️ not tested"
else
    # no badge on its line: update-readme only writes the overall badge when every CP version gives the same result
    ci_status="no_badge"
    ci_message="no CI badge for $dir2 (the results may differ between CP versions), see https://kafka-docker-playground.io/#/content"
    log_line="🤖 CI status: 🤷‍♂️ $ci_message"
fi

if [[ -n "$json" ]]
then
    print_ci_json "$ci_status" "$url" "$ci_message"
fi

# the published badges are the ones of the docker runs: with --podman --logs, say so (the issue below is the podman one)
if [[ -n "$podman" ]] && [[ -n "$example_line" ]]
then
    log_line="${log_line/🤖 CI status:/🤖 CI status (docker runs):}"
fi
if [ "$ci_status" == "fail" ]
then
    logwarn "$log_line"
else
    log "$log_line"
fi

if [[ ! -n "$logs" ]]
then
    exit 0
fi

if [[ $(type -f gh 2>&1) =~ "not found" ]]
then
    logerror "❌ --logs needs the GitHub CLI, visit https://cli.github.com/manual/installation to install"
    exit 1
fi

repo="vdesabou/kafka-docker-playground"

# CI issue titles, see update-readme: only the first '-' becomes a '/' (multi-data-center/replicator-executable -> multi/data-center-replicator-executable)
issue_dir=$(echo "$dir2" | sed 's/\//-/g' | sed 's/-/\//')
title="🔥 $issue_dir"
job_suffix_regex=" plaintext ?$"
job_label="plaintext"
if [[ "$environment" == cfk* ]] && [[ -n "$podman" ]]
then
    title="🔥 $issue_dir (cfk, podman)"
    job_suffix_regex=" cfk 🦭$"
    job_label="cfk 🦭"
elif [[ "$environment" == cfk* ]]
then
    title="🔥 $issue_dir (cfk)"
    job_suffix_regex=" cfk ?$"
    job_label="cfk"
elif [[ -n "$podman" ]]
then
    title="🔥 $issue_dir (podman)"
    job_suffix_regex=" plaintext 🦭$"
    job_label="plaintext 🦭"
fi

# a failed search (rate limit of the search API: 30 per minute) is an error, not "no open CI issue"
if ! issues_json=$(gh issue list --repo "$repo" --state open --search "\"$title\" in:title" --json number,title --limit 50 2> "$tmp_dir/gh.err")
then
    logerror "❌ could not search the GitHub issues for <$title>: $(head -3 "$tmp_dir/gh.err" | tr '\n' ' ')"
    exit 1
fi
issue_number=$(echo "$issues_json" | jq -r --arg title "$title" '.[] | select(.title == $title) | .number' | head -1)
if [ -z "$issue_number" ]
then
    log "✅ no open CI issue <$title>: no failure logs to show"
    exit 0
fi

# the latest CI occurrence: body or comment with a job url (human or triage comments have none)
occurrence=$(gh issue view "$issue_number" --repo "$repo" --json body,comments -q '[.body] + [.comments[].body] | map(select(test("/actions/runs/[0-9]+/job/[0-9]+"))) | last')
# the job url is on the '🔥 CP ...' header line: the embedded logs contain other job urls
# (e.g. '🐛 github issue: .../job/...' printed by playground run), never take the last one
job_url=$(echo "$occurrence" | grep -m1 -E "^🔥 CP " | grep -oE "https://github.com/$repo/actions/runs/[0-9]+/job/[0-9]+" | head -1)
if [ -z "$job_url" ]
then
    job_url=$(echo "$occurrence" | grep -oE "https://github.com/$repo/actions/runs/[0-9]+/job/[0-9]+" | head -1)
fi
if [ -z "$job_url" ]
then
    logerror "❌ no CI job url found in issue #$issue_number (https://github.com/$repo/issues/$issue_number)"
    exit 1
fi
run_id=$(echo "$job_url" | sed -E 's#.*/runs/([0-9]+)/job/.*#\1#')

# issues often link a sibling job of the same run: pick the one running this example in this environment
if ! run_json=$(gh run view "$run_id" --repo "$repo" --json jobs,headSha,createdAt 2> "$tmp_dir/gh.err")
then
    logerror "❌ could not read the jobs of run $run_id ($job_url): $(head -3 "$tmp_dir/gh.err" | tr '\n' ' ')"
    exit 1
fi
job_id=$(echo "$run_json" | jq -r --arg dir "$dir2" --arg suffix "$job_suffix_regex" '[.jobs[] | select(.name | contains(" " + $dir + " ")) | select(.name | test($suffix))][0].databaseId // empty')
if [ -z "$job_id" ]
then
    # GitHub cuts job names at 1021 characters: with a long test list, the environment at the end of the name is gone
    # (and the last directories too). The job log still has the full 'run-tests.sh "<tests>" "<tag>" "<environment>"' line.
    # A run is all podman or all docker: podman when another job name of the run ends with 🦭
    wanted_env="plaintext"
    [[ "$environment" == cfk* ]] && wanted_env="cfk"
    run_podman=$(echo "$run_json" | jq -r '[.jobs[].name | select(length < 1000) | test("🦭$")] | any')
    if { [ -n "$podman" ] && [ "$run_podman" == "true" ]; } || { [ -z "$podman" ] && [ "$run_podman" != "true" ]; }
    then
        for candidate_id in $(echo "$run_json" | jq -r '.jobs[] | select((.name | length) >= 1000) | .databaseId')
        do
            if ! gh api --allow-escape-sequences "repos/$repo/actions/jobs/$candidate_id/logs" > "$tmp_dir/candidate.log" 2> /dev/null
            then
                continue
            fi
            # the three quoted arguments: "<tests>" "<tag>" "<environment>"
            run_tests_args=$(grep -m1 -E 'run-tests\.sh "' "$tmp_dir/candidate.log" | grep -oE '"[^"]*"' | tr -d '"')
            candidate_tests=$(echo "$run_tests_args" | sed -n 1p)
            candidate_env=$(echo "$run_tests_args" | sed -n 3p)
            if [ "$candidate_env" == "$wanted_env" ] && [[ " $candidate_tests " == *" $dir2 "* ]]
            then
                job_id="$candidate_id"
                break
            fi
        done
        rm -f "$tmp_dir/candidate.log"
    fi
fi
if [ -z "$job_id" ]
then
    # the linked job runs other examples: reading it would only show unrelated scripts
    logwarn "🤷 issue #$issue_number links run $run_id, which has no '$job_label' job running $dir2: the issue may be stale (reported from another run's result)"
    echo "   🔗 $job_url"
    echo "   🐛 https://github.com/$repo/issues/$issue_number"
    exit 0
fi
head_sha=$(echo "$run_json" | jq -r '.headSha // empty')
run_date=$(echo "$run_json" | jq -r '.createdAt // empty')

header=$(echo "$occurrence" | grep -m1 -E "^🔥 CP " | sed -E 's/ 📄.*//')
log "🔥 latest failure reported in https://github.com/$repo/issues/$issue_number"
if [ -n "$header" ]
then
    echo "   $header"
fi
echo "   🔗 https://github.com/$repo/actions/runs/$run_id/job/$job_id"
echo "   🕐 run of $run_date on commit ${head_sha:0:9}"

# the full log: 'gh run view --log' truncates long jobs
if ! gh api --allow-escape-sequences "repos/$repo/actions/jobs/$job_id/logs" > "$tmp_dir/job.log" 2> "$tmp_dir/error.log"
then
    logerror "❌ could not download the log of job $job_id (logs are kept 30 days)"
    cat "$tmp_dir/error.log"
    exit 1
fi
sed -E -e 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z //' -e 's/\x1b\[[0-9;]*m//g' "$tmp_dir/job.log" > "$tmp_dir/clean.log"

# one section per script of the example: from "Executing <script> in dir <dir>" to its RESULT line
awk -v dir="$dir2" -v out="$tmp_dir/section" '
    index($0, "🚀 Executing ") && index($0, " in dir " dir) && $0 ~ (" in dir " dir "$") {
        script = $0
        sub(/^.*🚀 Executing /, "", script)
        sub(/ in dir .*$/, "", script)
        n++
        file = out "-" n
        print script > (out "-" n ".name")
        close(out "-" n ".name")
        capture = 1
    }
    capture { print > file }
    capture && index($0, "RESULT: ") && index($0, " in dir " dir " ") {
        if (index($0, "RESULT: FAILURE")) print "failure" > (file ".status")
        else print "other" > (file ".status")
        close(file ".status")
        close(file)
        capture = 0
    }
' "$tmp_dir/clean.log"

# every distinct record of the failing scripts, for the HTML report (see summarize_log_errors)
records_file="$tmp_dir/records"
: > "$records_file"
section_args=()
nb_failures=0
for status_file in "$tmp_dir"/section-*.status
do
    [ -f "$status_file" ] || continue
    if [ "$(cat "$status_file")" != "failure" ]
    then
        continue
    fi
    section="${status_file%.status}"
    script=$(cat "$section.name")
    nb_failures=$((nb_failures+1))
    echo ""
    log "🔥 $script failed, last lines before the failure:"
    awk '/RESULT: FAILURE for .* \(took/ { exit } { print }' "$section" | tail -25 > "$section.tail"
    sed 's/^/   /' "$section.tail"
    section_args+=(--section "🔥 $script: last lines before the failure" "$section.tail")
    echo ""
    log "🔎 ERROR/FATAL digest of $script in the CI job"
    # the runner's own failure messages are already shown above, keep the causes
    grep -v -E "RESULT: FAILURE|has failed after [0-9]+ attempts|^playground container display-error-all$|🔥 #+$" "$section" \
        | PG_LOG_DIGEST_RECORDS_FILE="$records_file" PG_LOG_DIGEST_LABEL="$script" summarize_log_errors "$max_findings" \
        | sed 's/ or narrow with --since$//'
done

if [ $nb_failures -gt 0 ]
then
    echo ""
    report_name=$(printf '%s' "$dir2-${job_label%% *}${podman:+-podman}" | tr -c 'A-Za-z0-9._-' '_')
    write_log_records_report "$records_file" "$output_dir/ci-result-${report_name}-${job_id}.html" "$no_open" \
        --title "$dir2 ($job_label)" --heading "🤖 CI failure" --unit script \
        --command "playground get-ci-result --test $dir2 --logs" \
        --link "🐛 issue #$issue_number" "https://github.com/$repo/issues/$issue_number" \
        --link "🔗 job $job_id (run of $run_date, commit ${head_sha:0:9})" "https://github.com/$repo/actions/runs/$run_id/job/$job_id" \
        "${section_args[@]}"
fi

if [ $nb_failures -eq 0 ]
then
    nb_passed=$(ls "$tmp_dir"/section-*.status 2>/dev/null | wc -l | tr -d ' ')
    if [ "$nb_passed" -gt 0 ]
    then
        log "✅ the $nb_passed script(s) of $dir2 run in job $job_id passed: issue #$issue_number may be stale (fixed since, or reported from an older result)"
    else
        logwarn "🤷 no script of $dir2 ran to completion in job $job_id, it may have been cancelled or timed out. Full log: gh api repos/$repo/actions/jobs/$job_id/logs"
    fi
fi

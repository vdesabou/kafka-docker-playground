#!/bin/bash

tag="$2"
flag_tag=""
if [ "$tag" != "" ]
then
    flag_tag="--tag $tag"
    export TAG=$tag
fi

environment="$3"
flag_environment=""
if [ "$environment" != "" ]
then
    flag_environment="--environment $environment"
    export PLAYGROUND_ENVIRONMENT=$environment
fi

IGNORE_CHECK_FOR_DOCKER_COMPOSE=true
# not exported on purpose: each example sources utils.sh again and builds the connect image only if it really runs
SKIP_MAYBE_CREATE_IMAGE=true
DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" >/dev/null && pwd )"
source ${DIR}/../scripts/utils.sh

# the job logs are public: mask the environment / cluster names and the account ids of the CI variables
ci_mask_identifiers

# results of a podman run are stored with a -podman suffix, like -cfk: they must neither
# overwrite nor be reused for the docker results that drive the README badges
container_engine=$(get_container_engine)

# go to root folder
cd ${DIR}/..

latest_tag=$(grep "default tag" ./scripts/utils.sh | cut -d "=" -f 2 | cut -d " " -f 1)

# A hung example is killed after PLAYGROUND_TEST_TIMEOUT (default 60m, the slowest examples take about 45 min;
# 120m for the scripts that deploy Confluent Platform with cp-ansible, see test_timeout)
# instead of blocking its CI job until the 6 hours limit: the other examples of the job still run, and the EXIT
# trap of 'playground run' deletes the fully managed connectors it created.
# 'run -f <script>' must stay the words 2 to 4: retry reads the script name in the 4th one.
function playground_with_timeout() {
    if ! command -v timeout > /dev/null 2>&1
    then
        playground "$@"
        return $?
    fi
    # --kill-after: time left to the EXIT trap of 'playground run' to delete the connectors
    timeout --signal=TERM --kill-after=120s "${test_timeout:-${PLAYGROUND_TEST_TIMEOUT:-60m}}" "${DIR}/cli/playground" "$@"
}

# the timeout of a script: PLAYGROUND_TEST_TIMEOUT when set, else 120m for the scripts that start the ansible environment
# (several cp-ansible playbooks: other/cp-ansible-day2/enable-rbac.sh takes 38 min on docker, about 80 min on podman),
# else 60m
function test_timeout_of() {
    if [ -n "${PLAYGROUND_TEST_TIMEOUT:-}" ]
    then
        echo "$PLAYGROUND_TEST_TIMEOUT"
    elif grep -q -- "--environment ansible" "$1" 2> /dev/null
    then
        echo "120m"
    else
        echo "60m"
    fi
}

# seconds as "1h 2min 3sec" ("2min 3sec" under an hour)
function duration_of() {
    local s=$1
    if [ "$s" -ge 3600 ]
    then
        echo "$((s / 3600))h $(((s / 60) % 60))min $((s % 60))sec"
    else
        echo "$((s / 60))min $((s % 60))sec"
    fi
}

# name of the result file of a script: <TAG>-<testdir>-<connector tag>-<script>[-cfk…][-podman]
# (results of cfk and podman runs must neither overwrite nor be reused for the plaintext docker results)
function result_file_name() {
    local connector_tag="$1"
    local script="$2"
    local name="$TAG-$testdir-$connector_tag-$script"
    if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
    then
        name="$name-$PLAYGROUND_ENVIRONMENT"
    fi
    if [ "$container_engine" = "podman" ]
    then
        name="$name-podman"
    fi
    echo "$name"
}

# entries of the folder of a test that are documentation, written by CI or another test: a change in them does not re-run it
function is_not_a_test_dependency() {
    case "$1" in
        *.md|config-*.txt|config-*.json|.gitignore|stop.sh|*.png|*.jpg|*.jpeg|*.gif|*.svg|*.sh)
            return 0
            ;;
    esac
    return 1
}

# top-level entries of the current folder (tracked by git) that the script $1 depends on, one per line:
# - the script itself
# - the entries it mentions, and the ones mentioned by those (docker compose files, helpers, properties…), until nothing new
# - the entries that no script nor docker compose file of the folder mentions (they could be used through a variable)
# Left out: README, config-<class>.txt|json (refreshed by CI), images, and the other scripts unless the script mentions them
function test_dependency_entries() {
    local script="$1"
    local entries entry references all_references found
    local -a selected=("$script")

    entries=$(git ls-files -- . 2>/dev/null | cut -d / -f 1 | LC_ALL=C sort -u)
    references=$(cat "$script")
    found=1
    while [ $found -eq 1 ]
    do
        found=0
        for entry in $entries
        do
            if [[ " ${selected[*]} " == *" $entry "* ]] || [[ "$entry" == *.md ]] || [[ "$entry" == config-*.txt ]] || [[ "$entry" == config-*.json ]]
            then
                continue
            fi
            # a substring test, not one grep per entry: a false match only adds a dependency
            if [[ "$references" == *"$entry"* ]]
            then
                selected+=("$entry")
                found=1
                case "$entry" in
                    *.yml|*.yaml|*.sh|*.bash|*.properties|*.conf|*.cfg|*.env|*.ini|*.sql|*.json|*.xml|*.txt)
                        if [ -f "$entry" ]
                        then
                            references="$references"$'\n'"$(cat "$entry")"
                        fi
                        ;;
                esac
            fi
        done
    done

    all_references=$(cat ./*.sh ./*.yml ./*.yaml ./*.bash 2>/dev/null)
    for entry in $entries
    do
        if [[ " ${selected[*]} " == *" $entry "* ]] || is_not_a_test_dependency "$entry"
        then
            continue
        fi
        if [[ "$all_references" != *"$entry"* ]]
        then
            selected+=("$entry")
        fi
    done

    printf '%s\n' "${selected[@]}" | LC_ALL=C sort -u
}

# fingerprint of what a test runs (see test_dependency_entries), stored in its result: the test re-runs when it changes.
# Full-line comments, blank lines and trailing spaces don't count: a comment or a reformatting does not re-run it.
# Run from the folder of the test.
function test_fingerprint() {
    local script="$1"
    local entry file sha="shasum -a 256"
    if command -v sha256sum > /dev/null 2>&1
    then
        sha="sha256sum"
    fi
    test_dependency_entries "$script" | while IFS= read -r entry
    do
        git ls-files -- "$entry" 2>/dev/null | while IFS= read -r file
        do
            echo "== $file"
            if [ -L "$file" ]
            then
                echo "-> $(readlink "$file")"
                continue
            fi
            case "$file" in
                *.sh|*.bash|*.yml|*.yaml|*.properties|*.conf|*.cfg|*.env)
                    # awk ends every line with a newline: a missing newline at the end of the file does not count either
                    awk '{ sub(/[ \t\r]+$/, "") } /^[ \t]*#/ { next } NF { print }' "$file"
                    ;;
                *)
                    cat "$file"
                    echo
                    ;;
            esac
        done
    done | $sha | cut -c 1-16
}

nb_test_failed=0
nb_test_skipped=0
failed_tests=""
skipped_tests=""
last_checked_connector_path=""

test_list="$1"
if [ "$1" = "ALL" ]
then
    test_list=$(grep "🚀" ${DIR}/../.github/workflows/ci.yml | cut -d '"' -f 2 | tr '\n' ' ' | tr ' ' '\n' | grep -v "^🚀" | tr '\n' ' ')
fi

playground config container-kill-all-before-run true

# the previous results are read from the ci-results branch (see ci_results_download). The new ones are written to
# CI_RESULTS_OUTBOX (ci/ and ci_output/), uploaded as artifacts by ci.yml then merged into the branch by its
# "Publish CI results" job: without CI_RESULTS_OUTBOX (a local run), they are not stored
ci_results_dir=$(mktemp -d -t pg-ci-results-XXXXXXXXXX)
if ! ci_results_download "$ci_results_dir"
then
    logwarn "⚠️ the previous CI results could not be read from the $CI_RESULTS_BRANCH branch: every test runs"
fi
if [ -z "$CI_RESULTS_OUTBOX" ]
then
    logwarn "⏭️ CI_RESULTS_OUTBOX is not set: the results of this run are not stored"
fi
# a run started with force_run (playground force-ci): the previous results of the tests are ignored
if [ "$CI_FORCE_RUN" == "true" ]
then
    log "🔁 CI_FORCE_RUN: the tests run even if they already ran with the same versions"
fi
# ci_result_store <file> <ci|ci_output>
function ci_result_store () {
    [ -n "$CI_RESULTS_OUTBOX" ] || return 1
    mkdir -p "$CI_RESULTS_OUTBOX/$2" && cp "$1" "$CI_RESULTS_OUTBOX/$2/"
}

# list open GH issues and the connector versions (Confluent Hub) once, instead of once per directory
open_issues=$(gh issue list --state open --limit 500 --json number,title 2>/dev/null)
get_connector_versions_from_hub /tmp/README.txt

for dir in $test_list
do
    if [ ! -d $dir ]
    then
        log "####################################################"
        log "⏭ skipping dir $dir, not a directory"
        log "####################################################"
        continue
    fi

    # Skip non-connect examples when using CfK environment (except the deep dive labs: cfk.sh runs there, see below, and
    # the CFK day-2 examples)
    if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]] && [[ ! "$dir" =~ ^connect/ ]] && [ "$dir" != "other/deep-dive-labs" ] && [ "$dir" != "other/cfk-day2" ]
    then
        log "####################################################"
        log "⏭ skipping dir $dir, CfK environment only supports connect/ examples"
        log "####################################################"
        continue
    fi

    # Skip fully managed connector examples when using podman: the connector runs in Confluent Cloud,
    # the container engine makes no difference
    if [ "$container_engine" = "podman" ] && [[ "$dir" =~ ^ccloud/(fm-|fully-managed-|custom-connector-) ]]
    then
        log "####################################################"
        log "⏭ skipping dir $dir, fully managed connector examples are not run with podman"
        log "####################################################"
        continue
    fi

    # the nightly runs only a smoke list with cfk on podman (CFK_PODMAN_SMOKE_ONLY, set by the execute_test job of
    # ci.yml): the other failures were duplicates of the cfk (docker) or podman (plaintext) ones
    if [ "$CFK_PODMAN_SMOKE_ONLY" = "true" ] && [ "$container_engine" = "podman" ] && [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]] && ! grep -v '^#' ${DIR}/tests-cfk-podman-smoke.txt | grep -qxF "$dir"
    then
        log "####################################################"
        log "⏭ skipping dir $dir, not in scripts/tests-cfk-podman-smoke.txt (cfk on podman)"
        log "####################################################"
        continue
    fi

    cd $dir > /dev/null
    testdir=$(echo "$dir" | sed 's/\//-/g')

    # 🤖 CI: ignore examples with github issues opened and with label 'CI ignore ⏭️' #7203
    # same name as the issues created by update-readme: only the first '-' becomes a '/' (multi-data-center/replicator-executable -> multi/data-center-replicator-executable)
    issue_dir=$(echo "$dir" | sed 's/\//-/g' | sed 's/-/\//')
    title="🔥 ${issue_dir}"
    if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
    then
        title="🔥 ${issue_dir} ($PLAYGROUND_ENVIRONMENT)"
    fi
    # podman failures have their own issues (see update-readme): "(podman)", "(cfk, podman)"
    if [ "$container_engine" = "podman" ]
    then
        if [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]]
        then
            title="🔥 ${issue_dir} ($PLAYGROUND_ENVIRONMENT, podman)"
        else
            title="🔥 ${issue_dir} (podman)"
        fi
    fi
    issue_number=$(echo "$open_issues" | jq -r --arg title "$title" '.[] | select(.title == $title) | .number' 2>/dev/null | head -1)
    if [ -n "$issue_number" ]
    then
        gh issue view ${issue_number} --json labels --jq '.labels[].name' 2>/dev/null | grep -Fx "CI ignore ⏭️" > /dev/null 2>&1
        if [ $? == 0 ]
        then
            log "####################################################"
            log "🐛 Skipping as test has an opened GH issue (${issue_number} $title) with label 'CI ignore ⏭️'"
            log "####################################################"
            skipped_tests=$skipped_tests"$dir\n"
            let "nb_test_skipped++"
            cd - > /dev/null
            continue
        fi
    fi
        
    for script in *.sh
    do
        force_test_connector_plugin_version=0
        if [[ "$script" = "stop.sh" ]]
        then
            continue
        fi

        # the deep dive labs need the plaintext environment, except cfk.sh, the lab of the CFK page
        if [ "$dir" == "other/deep-dive-labs" ] && [[ "$PLAYGROUND_ENVIRONMENT" == cfk* ]] && [ "$script" != "cfk.sh" ]
        then
            continue
        fi

        # check for ignored scripts in scripts/tests-ignored.txt (whole line: csv.sh must not match s3-csv.sh)
        if grep -qxF "$script" ${DIR}/tests-ignored.txt
        then
            log "####################################################"
            log "⏭ skipping $script in dir $dir"
            log "####################################################"
            continue
        fi

        # the assuming IAM role variants assume AWS_STS_ROLE_ARN, from the AWS credentials of CI (role chaining, see
        # handle_aws_assume_role_credentials): without that role they would fail before anything else
        if [[ "$script" == *assum*iam-role* ]] && [ -z "$AWS_STS_ROLE_ARN" ]
        then
            log "####################################################"
            log "⏭ skipping $script in dir $dir: it assumes an IAM role, AWS_STS_ROLE_ARN is not set"
            log "####################################################"
            continue
        fi

        # the GCP examples need a service account key, which CI no longer has (no static keys; the Confluent GCP
        # connectors and the fully managed ones accept no keyless credentials): skip them instead of failing
        # (GCP_CONNECTOR_NEEDS_SERVICE_ACCOUNT_KEY=true: a self-managed connector that refuses ADC)
        if [ -z "$GCP_KEYFILE_CONTENT" ] && grep -qE "GCP_KEYFILE_CONTENT|GCP_CONNECTOR_NEEDS_SERVICE_ACCOUNT_KEY=true" "$script"
        then
            log "####################################################"
            log "⏭ skipping $script in dir $dir: it needs a GCP service account key, GCP_KEYFILE_CONTENT is not set"
            log "####################################################"
            continue
        fi

        # check for scripts containing "repro"
        if [[ "$script" == *"repro"* ]]; then
            log "####################################################"
            log "⏭ skipping reproduction model $script in dir $dir"
            log "####################################################"
            continue
        fi

        # check for scripts containing "fm-"
        if [[ "$script" == *"fm-"* ]] && [ "$tag" != "$latest_tag" ]
        then
            log "####################################################"
            log "⏭ skipping fully managed connector test $script in dir $dir" as $tag is not latest $latest_tag
            log "####################################################"
            file="/tmp/$(result_file_name "" "$script")"
            rm -f $file
            echo "|$(date +%s)|skipped|$GITHUB_RUN_ID|$(test_fingerprint "$script")" > $file
            ci_result_store "$file" ci && log "📄 INFO: <$file> stored with the results of this run"
            continue
        fi

        log "####################################################"
        log "🕹 processing $script in dir $dir"
        log "####################################################"

        THE_CONNECTOR_TAG=""
        if [[ "$dir" == "connect"* ]]
        then
            docker_compose_file=$(grep "start-environment" "$script" |  awk '{print $6}' | cut -d "/" -f 2 | cut -d '"' -f 1 | tail -n1 | xargs)

            if [ "${docker_compose_file}" != "" ] && [ -f "${docker_compose_file}" ]
            then
                connector_path=$(grep "CONNECT_PLUGIN_PATH" "${docker_compose_file}" | cut -d "/" -f 5 | head -1)
                # remove any extra comma at the end (when there are multiple connectors used, example S3 source)
                connector_path=$(echo "$connector_path" | cut -d "," -f 1)
                owner=$(echo "$connector_path" | cut -d "-" -f 1)
                name=$(echo "$connector_path" | cut -d "-" -f 2-)

                if [ "$connector_path" != "" ]
                then
                    THE_CONNECTOR_TAG=$(grep "$connector_path " /tmp/README.txt | cut -d "|" -f 3 | sed 's/^[[:blank:]]*//;s/[[:blank:]]*$//')

                    if [ "$connector_path" = "confluentinc-kafka-connect-jdbc" ]
                    then
                        if ! version_gt ${TAG} "5.9.0"
                        then
                            # for version less than 6.0.0, use JDBC with same version
                            # see https://github.com/vdesabou/kafka-docker-playground/issues/221
                            THE_CONNECTOR_TAG=${TAG}
                        fi
                    fi
                    
                    # a connector plugin released on Hub in the last day that is not THE_CONNECTOR_TAG yet (the connector
                    # versions of /tmp/README.txt come from a fallback README that lags behind Hub): the result file name
                    # still has the previous version, re-run with the new one. When THE_CONNECTOR_TAG is already the new
                    # version, its result file name is new: the test runs once, no need to force it on each CI run.
                    # (only once per plugin: consecutive scripts and directories often use the same one)
                    if [ "$connector_path" != "$last_checked_connector_path" ]
                    then
                        hub_versions=$(playground connector-plugin versions --connector-plugin "$owner/$name" --force-refresh --last 1 --json 2>/dev/null)
                        hub_latest_version=$(echo "$hub_versions" | jq -r '.latest // empty' 2>/dev/null)
                        hub_latest_days_ago=$(echo "$hub_versions" | jq -r '.versions[-1].days_ago // empty' 2>/dev/null)
                        last_checked_connector_path="$connector_path"
                    fi
                    if [[ "$hub_latest_days_ago" =~ ^[0-9]+$ ]] && [ "$hub_latest_days_ago" -le 1 ] && [ -n "$hub_latest_version" ] && [ "$hub_latest_version" != "$THE_CONNECTOR_TAG" ]
                    then
                        force_test_connector_plugin_version=1
                    fi
                fi
            fi
        fi

        file=$(result_file_name "$THE_CONNECTOR_TAG" "$script")
        result_file="$ci_results_dir/ci/$file"
        fingerprint=$(test_fingerprint "$script")
        exists=""
        if [ -f "$result_file" ]
        then
            exists="$file"
        fi
        # a fully managed connector runs in Confluent Cloud: the CP version (TAG) of the result file does not matter.
        # Without a result for this TAG (a new default CP version), reuse the latest result of another CP version
        # (copied under this TAG, for update-readme), then the usual rules below decide (failure, 14 days, change)
        result_tag="$TAG"
        if [ -z "$exists" ] && [[ "$dir" =~ ^ccloud/(fm-|fully-managed-|custom-connector-) ]]
        then
            file_without_tag="${file#"$TAG"}"
            # newest CP version first; a "skipped" result (CP version not the latest one, see above) is not a real run
            for previous_file in $(ls "$ci_results_dir/ci" 2>/dev/null | awk -v suffix="$file_without_tag" '{ name=$NF; n=length(name)-length(suffix); if (n>0 && substr(name, n+1)==suffix && substr(name, 1, n) ~ /^[0-9]+[.][0-9]+[.][0-9]+$/) print name }' | sort -t '-' -k 1,1 -V -r)
            do
                if [ "$(tail -1 "$ci_results_dir/ci/$previous_file" | cut -d "|" -f 3)" != "skipped" ]
                then
                    log "♻️ no result with CP $TAG for fully managed connector test $dir/$script, reusing $previous_file (the CP version does not matter for a fully managed connector)"
                    # copied under this TAG, and stored with the results of this run (for update-readme)
                    cp "$ci_results_dir/ci/$previous_file" "$result_file"
                    ci_result_store "$result_file" ci
                    exists="$previous_file"
                    result_tag="${previous_file%%-*}"
                    break
                fi
            done
        fi
        if [ "$CI_FORCE_RUN" == "true" ] && [ -n "$exists" ]
        then
            log "🔁 CI_FORCE_RUN: ignoring the previous result of $dir/$script"
            exists=""
        fi
        if [ -z "$exists" ]; then
            log "no previous result for $dir/$script ($file), scheduling execution"
            :
        else
            previous_fingerprint=""
            rm -f /tmp/$file
            cp "$result_file" /tmp/
            if [ ! -f /tmp/$file ]
            then
                logwarn "Error getting $result_file"
                elapsed_time=999999999999
            else
                last_execution_time=$(cat /tmp/$file | tail -1 | cut -d "|" -f 2)
                status=$(cat /tmp/$file | tail -1 | cut -d "|" -f 3)
                now=$(date +%s)
                elapsed_time=$((now-last_execution_time))
                gh_run_id=$(cat /tmp/$file | tail -1 | cut -d "|" -f 4)
                # empty for a result written before the fingerprints
                previous_fingerprint=$(cat /tmp/$file | tail -1 | cut -d "|" -f 5)

                if [ ! -f /tmp/${gh_run_id}_1.json ]
                then
                    for i in {1..10}
                    do  
                        # https://docs.github.com/en/rest/actions/workflow-runs?apiVersion=2022-11-28#get-a-workflow-run
                        curl_output=$(curl -s -o /tmp/${gh_run_id}_${i}.json -w %{http_code} -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28"  -H "Authorization: Bearer $CI_GITHUB_TOKEN" "https://api.github.com/repos/vdesabou/kafka-docker-playground/actions/runs/${gh_run_id}/jobs?per_page=50&page=${i}")
                        if [ $curl_output -ne 200 ]
                        then
                            logerror "❌ curl request <https://api.github.com/repos/vdesabou/kafka-docker-playground/actions/runs/${gh_run_id}/jobs?per_page=50&page=${i}> failed with error code $curl_output!"
                            cat "/tmp/${gh_run_id}_${i}.json"
                            break
                        fi
                        # the last page: fewer jobs than per_page
                        if [ "$(jq '.jobs | length' "/tmp/${gh_run_id}_${i}.json" 2>/dev/null || echo 0)" -lt 50 ]
                        then
                            break
                        fi
                    done
                fi
                
                # the CP version in the job name is the one of the run that wrote the result (another one for a reused fully managed result)
                v=$(echo ${result_tag:-$tag} | sed -e 's/\./[.]/g')
                # CI job names end with "<playground_environment>" (+ " 🦭" on podman): the same test list runs in several jobs
                job_name_end_regex=" ${environment:-plaintext} ?$"
                if [ "$container_engine" = "podman" ]
                then
                    job_name_end_regex=" ${environment:-plaintext} 🦭$"
                fi
                html_url=""
                for job_name_regex in "${v}.*${dir}.*${job_name_end_regex}" "${v}.*${dir}"; do
                    for i in {1..10}; do
                        html_url=$(jq -r --arg re "$job_name_regex" '[.jobs[]? | select(.name | test($re)) | .html_url][0]' "/tmp/${gh_run_id}_${i}.json" 2>/dev/null)
                        if [ "$html_url" != "" ] && [ "$html_url" != "null" ]; then 
                            break 2
                        fi
                    done
                done

                if [ "$html_url" = "" ] || [ "$html_url" = "null" ]
                then
                    logerror "Could not retrieve job url!"
                fi
            fi

            # how long a test may go without running when nothing changed
            max_age=1209600   # 14 days
            if [[ "$dir" == "ccloud/fm-"* ]]
            then
                max_age=2592000   # 30 days for a fully managed connector
            fi

            # for servicenow tests, run tests at least every 4 days
            if [[ "$dir" == "connect/connect-servicenow-"* ]] && [[ $elapsed_time -gt 322560 ]]
            then
                log "####################################################"
                log "⌛ Test with CP $TAG and connector $THE_CONNECTOR_TAG has already been executed successfully $(displaytime $elapsed_time) ago, more than 4 days ago...re-running. Test url: $html_url"
                log "####################################################"
            # for couchbase tests, run tests at least every 3 weeks
            elif [[ "$dir" == "ccloud/fm-couchbase-"* ]] && [[ $elapsed_time -gt 1814400 ]]
            then
                log "####################################################"
                log "⌛ Test with CP $TAG and connector $THE_CONNECTOR_TAG has already been executed successfully $(displaytime $elapsed_time) ago, more than 3 weeks ago...re-running. Test url: $html_url"
                log "####################################################"
            elif [[ $force_test_connector_plugin_version == 1 ]]
            then
                log "####################################################"
                log "🔌 Test with CP $TAG and connector $THE_CONNECTOR_TAG has already been executed successfully $(displaytime $elapsed_time) ago, but there is a new connector plugin on hub...re-running. Test url: $html_url"
                log "####################################################"
            # run at least every 14 days, even with no changes; 30 days for a fully managed connector: it runs in
            # Confluent Cloud, so a calendar run costs money and tests nothing new (the CP version does not matter
            # for it). A connector that did change is re-run earlier with playground force-ci
            elif [[ $elapsed_time -gt $max_age ]]
            then
                log "####################################################"
                log "⌛ Test with CP $TAG and connector $THE_CONNECTOR_TAG has already been executed successfully $(displaytime $elapsed_time) ago, more than $((max_age / 86400)) days ago...re-running. Test url: $html_url"
                log "####################################################"
            elif [ "$status" = "failure" ]
            then
                log "####################################################"
                log "🔥 Test with CP $TAG and connector $THE_CONNECTOR_TAG was failing $(displaytime $elapsed_time) ago...re-running. Test url: $html_url"
                log "####################################################"
            else
                changed=0
                if [ -n "$previous_fingerprint" ]
                then
                    # what the script runs changed (see test_fingerprint): not a README, a config-<class>.txt|json,
                    # a comment, or another script of the folder
                    if [ "$fingerprint" != "$previous_fingerprint" ]
                    then
                        changed=1
                        change_reason="a change has been noticed in $script or a file it uses (fingerprint $previous_fingerprint -> $fingerprint)"
                    fi
                else
                    # result written before the fingerprints: last commit of the folder, without the files that are not a dependency
                    now=$(date +%s)
                    last_git_commit=$(git log --format=%ct -- . ':(exclude)*.md' ':(exclude)config-*.txt' ':(exclude)config-*.json' ':(exclude)*.png' ':(exclude)*.jpg' ':(exclude)*.gif' ':(exclude)*.svg' | head -1)
                    if [[ $last_git_commit -gt $last_execution_time ]]
                    then
                        changed=1
                        change_reason="a change has been noticed $(displaytime $((now-last_git_commit))) ago"
                    fi
                fi
                if [ $changed -eq 1 ]
                then
                    log "####################################################"
                    log "🆕 Test with CP $TAG and connector $THE_CONNECTOR_TAG has already been executed successfully $(displaytime $elapsed_time) ago, but $change_reason. Test url: $html_url"
                    log "####################################################"
                else
                    log "####################################################"
                    log "✅ Skipping as test with CP $TAG and connector $THE_CONNECTOR_TAG has already been executed successfully $(displaytime $elapsed_time) ago. Test url: $html_url"
                    log "####################################################"
                    skipped_tests=$skipped_tests"$dir[$script]\n"
                    let "nb_test_skipped++"
                    continue
                fi
            fi
        fi

        log "####################################################"
        log "🚀 Executing $script in dir $dir"
        log "####################################################"
        SECONDS=0
        tmp_dir=$(mktemp -d -t pg-XXXXXXXXXX)
        file_output="$tmp_dir/$(result_file_name "$THE_CONNECTOR_TAG" "$script").log"
        rm -f $file_output
        touch $file_output
        test_timeout=$(test_timeout_of "$PWD/$script")
        retry playground_with_timeout run -f "$PWD/$script" $flag_tag $flag_environment 2>&1 | tee "$file_output"
        ret=${PIPESTATUS[0]}
        if [ $ret -eq 124 ] || [ $ret -eq 137 ]
        then
            logerror "⏱️ $script in dir $dir was killed after $test_timeout (PLAYGROUND_TEST_TIMEOUT): it hung or is too slow"
        fi
        ELAPSED="took: $(duration_of $SECONDS)"
        let ELAPSED_TOTAL+=$SECONDS
        CUMULATED="cumulated time: $(duration_of $ELAPSED_TOTAL)"
        file="$tmp_dir/$(result_file_name "$THE_CONNECTOR_TAG" "$script")"
        rm -f $file
        touch $file
        if [ $ret -eq 0 ]
        then
            log "####################################################"
            log "✅ RESULT: SUCCESS for $script in dir $dir ($ELAPSED - $CUMULATED)"
            log "####################################################"

            echo "$connector_path|$(date +%s)|success|$GITHUB_RUN_ID|$fingerprint" > $file
        elif [ $ret -eq 107 ]
        then
            log "####################################################"
            log "💀 RESULT: KNOWN ISSUE #907 for $script in dir $dir ($ELAPSED - $CUMULATED)"
            log "####################################################"

            echo "$connector_path|$(date +%s)|known_issue#907|$GITHUB_RUN_ID|$fingerprint" > $file
        elif [ $ret -eq 111 ]
        then
            log "####################################################"
            log "⏭ RESULT: SKIPPED for $script in dir $dir ($ELAPSED - $CUMULATED)"
            log "####################################################"

            echo "$connector_path|$(date +%s)|skipped|$GITHUB_RUN_ID|$fingerprint" > $file
        else
            logerror "####################################################"
            logerror "🔥 RESULT: FAILURE for $script in dir $dir ($ELAPSED - $CUMULATED)"
            logerror "####################################################"

            echo "$connector_path|$(date +%s)|failure|$GITHUB_RUN_ID|$fingerprint" > $file

            failed_tests=$failed_tests"$dir[$script]\n"
            let "nb_test_failed++"
        fi
        if [ -f "$file" ]
        then
            ci_result_store "$file" ci && log "📄 INFO: <$file> stored with the results of this run"
        else
            logerror "$file could not be created"
            exit 1
        fi
        if [ -f "$file_output" ]
        then
            # uploaded to the ci-results branch (public): the CI secrets and variables are in the environment of this job only
            if ! sanitize_ci_log "$file_output"
            then
                logerror "❌ $file_output could not be sanitized, its content is not uploaded"
                echo "🔒 the output of this run could not be sanitized: see the logs of the GitHub Actions job" > "$file_output"
            fi
            ci_result_store "$file_output" ci_output && log "📄 INFO: <$file_output> stored with the outputs of this run"
        else
            logerror "$file_output could not be created"
            exit 1
        fi
        bash stop.sh
    done
    cd - > /dev/null
done

if [ -n "$GITHUB_RUN_NUMBER" ]
then
    # 🧹 Confluent Cloud topics created by the runs of this job and still on the shared cluster (kept at the end of a run
    # because a connector of another job used them): partitions are billed per hour, and the podman nightly has no
    # cleanup job. Without a ccloud example in the job, there is nothing recorded and it returns right away.
    "${DIR}/cli/playground" cloud-resources cleanup --recorded-topics-only --force
fi

if [ $nb_test_failed -eq 0 ]
then
    log "####################################################"
    log "✅ RESULT: SUCCESS"
    log "####################################################"
else
    logerror "####################################################"
    logerror "🔥 RESULT: FAILED $nb_test_failed tests failed:\n$failed_tests"
    logerror "####################################################"
    exit $nb_test_failed
fi

if [ $nb_test_skipped -ne 0 ]
then
    log "####################################################"
    log "⏭ RESULT: SKIPPED $nb_test_skipped tests skipped:\n$skipped_tests"
    log "####################################################"
fi
exit 0

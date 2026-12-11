tags="${args[--tags]}"
generate_for_kb="${args[--generate-for-kb]}"
skip_gh_issues="${args[--skip-gh-issues]}"
only_tests="${args[--tests]}"
close_fixed_issues_only="${args[--close-fixed-issues-only]}"
run_id="${args[--run-id]}"

if [ -z "$tags" ]
then
  # without --tags, nothing would be computed: use the default CP version, like the Update Docs workflow
  tags=$(grep '# default tag' "${root_folder}/scripts/utils.sh" | sed -E 's/.*TAG=([^ ]+).*/\1/')
  log "💯 --tags not set, using the default tag ${tags}"
fi
# only the result files of these CP versions are used (names start with <tag>-)
result_patterns=()
# with --tests, only the files of these tests (<tag>-<test folder with / replaced by ->-...)
only_tests=$(echo "$only_tests" | tr ' ' '\n' | sed -e 's|/*$||' -e '/^$/d' | tr '\n' ' ')
for image_version in $tags
do
  if [ -n "$only_tests" ]
  then
    for only_test in $only_tests
    do
      result_patterns+=("${image_version}-$(echo "$only_test" | sed 's/\//-/g')-*")
    done
  else
    result_patterns+=("${image_version}-*")
  fi
done
if [ -n "$close_fixed_issues_only" ]
then
  log "✅ --close-fixed-issues-only: only closing the 🔥 GitHub issues of fixed tests${run_id:+ that run $run_id executed}, nothing else is created, commented or generated"
fi

set +e
tmp_dir="/tmp/update-readme"
rm -rf $tmp_dir
mkdir -p "$tmp_dir"
if [ -z "$PG_VERBOSE_MODE" ]
then
    trap 'rm -rf $tmp_dir' EXIT
else
    log "🐛📂 not deleting tmp dir $tmp_dir"
fi

cd ${root_folder}

content_template_file=./docs/content-template.md
content_file=./docs/content.md
content_tmp_file=$tmp_dir/content.md
gh_msg_file=$tmp_dir/gh.txt
gh_msg_file_intro=$tmp_dir/gh_intro.txt
gh_msg_file_final=$tmp_dir/gh_final.txt

get_connector_versions_from_hub $tmp_dir/README.txt

ci_folder="$tmp_dir/ci"
log "Getting ci result files (${tags}) from the $CI_RESULTS_BRANCH branch"
rm -rf "$ci_folder" "$tmp_dir/ci-results"
mkdir -p "$ci_folder"
if ! ci_results_download "$tmp_dir/ci-results"
then
  # without the results, every test would look never run (content.md) and no 🔥 issue would be right
  logerror "❌ the CI results could not be read from the $CI_RESULTS_BRANCH branch of $CI_RESULTS_REPOSITORY"
  exit 1
fi
for pattern in "${result_patterns[@]}"
do
  find "$tmp_dir/ci-results/ci" -maxdepth 1 -type f -name "$pattern" -exec cp {} "$ci_folder/" \;
done

# only now: without the results, content.md is left as it is
cp $content_template_file $content_file

ci_output_folder="$tmp_dir/ci_output"
rm -rf "$ci_output_folder"
mkdir -p "$ci_output_folder"
# the output logs only go into the body of the 🔥 GitHub issues: the ci-output-* artifacts of the run that wrote each
# failed result (4th field), kept 30 days (repository retention setting)
if [ -z "$skip_gh_issues" ] && [ -z "$close_fixed_issues_only" ]
then
  log "Getting ci output log files of the failed tests (${tags}) from the artifacts of their runs"
  for ci_file in "$ci_folder"/*
  do
    [ -f "$ci_file" ] || continue
    last_line=$(tail -1 "$ci_file")
    [ "$(echo "$last_line" | cut -d "|" -f 3)" == "failure" ] || continue
    output_run_id=$(echo "$last_line" | cut -d "|" -f 4)
    [[ "$output_run_id" =~ ^[0-9]+$ ]] || continue
    if [ ! -d "$tmp_dir/ci_output_runs/$output_run_id" ]
    then
      mkdir -p "$tmp_dir/ci_output_runs/$output_run_id"
      if ! gh run download "$output_run_id" --repo "$CI_RESULTS_REPOSITORY" --pattern 'ci-output-*' --dir "$tmp_dir/ci_output_runs/$output_run_id" > /dev/null 2>&1
      then
        logwarn "⚠️ no ci-output artifact for run $output_run_id (expired after 30 days?): the 🔥 issues of its failures have no output"
      fi
    fi
    # one directory per artifact (job) of that run
    find "$tmp_dir/ci_output_runs/$output_run_id" -type f -name "$(basename "$ci_file").log" -exec cp {} "$ci_output_folder/" \; 2> /dev/null
  done
else
  log "⏭️ --skip-gh-issues: not getting ci output log files (only used in GitHub issues)"
fi

# list open GH issues once instead of once or twice per test (several hundred calls), refreshed after create
open_issues_file=$tmp_dir/open_issues.json
gh_issues_available=""
function refresh_open_issues () {
  for i in {1..3}
  do
    if gh issue list --state open --limit 500 --json number,title > $open_issues_file 2>/dev/null && jq -e 'type == "array"' $open_issues_file > /dev/null 2>&1
    then
      gh_issues_available="true"
      return
    fi
    sleep 5
  done
  # never manage issues from a stale or empty list: every failing test would get a duplicate issue
  logerror "❌ could not list open GH issues, GH issues will not be created, commented or closed"
  gh_issues_available=""
}
function get_open_issue_number () {
  jq -r --arg title "$1" '.[] | select(.title == $title) | .number' $open_issues_file | head -1
}
# the part of a (sanitized) failed run output that a 🔥 issue shows, folded: the lines before the failure, then the
# distinct ERROR/FATAL records of the run (same digest as playground get-ci-result --logs). Bounded: an issue body or
# comment holds 65536 characters, and several CP versions of a test can fail at once
function write_ci_failure_digest () {
  local file="$1" clean failure_line
  clean=$(mktemp)
  perl -pe 's/\e\[[0-9;]*[mGKH]//g; s/\r//g' "$file" > "$clean"
  # playground run logs "RESULT: FAILURE for <script>" once per attempt, then the container logs (display-error-all)
  # follow: the lines before the last one are the failure of the script. None: timeout or cancelled, the end of the run
  failure_line=$(grep -n "RESULT: FAILURE for " "$clean" | tail -1 | cut -d : -f 1)
  echo -e "<details><summary>🔎 Failure digest (lines before the failure, ERROR/FATAL records)</summary>\n"
  echo '````text'
  if [ -n "$failure_line" ]
  then
    head -n "$failure_line" "$clean" | tail -30 | cut -c 1-400
  else
    echo "(no RESULT: FAILURE line: timed out or cancelled? last lines of the run)"
    tail -30 "$clean" | cut -c 1-400
  fi
  echo '````'
  echo -e "\nERROR/FATAL records of the run:\n"
  echo '````text'
  # the runner's own failure messages are in the last lines above, keep the causes
  grep -v -E "has failed after [0-9]+ attempts|^playground container display-error-all$|🔥 #+$" "$clean" \
    | summarize_log_errors 10 | sed 's/, increase --max-findings or narrow with --since$/: playground get-ci-result --logs shows them/' \
    | head -c 15000
  echo '````'
  echo -e "\n</details>\n"
  rm -f "$clean"
}
refresh_open_issues

test_list=$(grep "🚀" ${root_folder}/.github/workflows/ci.yml | cut -d '"' -f 2 | tr '\n' ' ')
if [ -n "$only_tests" ]
then
  test_list="$only_tests"
  log "📁 --tests: only processing $test_list"
fi
declare -a TEST_FAILED
declare -a TEST_SUCCESS
nb_total_tests=0
nb_total_fail=0
nb_total_success=0

# podman results (container_engine=podman in CI) are stored with a -podman suffix
if [ -z "$skip_gh_issues" ] && [ -z "$close_fixed_issues_only" ] && ls "${ci_folder}"/*-podman > /dev/null 2>&1
then
  gh label create "podman" --description "fails when run with podman" --color "892CA0" > /dev/null 2>&1 || true
fi

# Loop through environments: regular CI and CfK, then the same on podman. The podman
# passes only manage GH issues: badges, README and the totals stay docker only
for environment_suffix in "" "-cfk" "-podman" "-cfk-podman"
do
  # the podman passes only manage GH issues (badges, content.md and the totals come from the docker passes): with
  # --skip-gh-issues (update-docs.yml) they would take minutes for nothing
  if [ -n "$skip_gh_issues" ] && [[ "$environment_suffix" == *podman ]]
  then
    log "⏭️ --skip-gh-issues: skipping the ${environment_suffix#-} pass (it only manages GitHub issues)"
    continue
  fi
  environment_label="ci"
  issue_title_suffix=""
  extra_labels=()
  # CI job names end with "<playground_environment>" (+ " 🦭" on podman): the same test list runs in several jobs
  job_name_end_regex=" plaintext ?$"
  # flags of playground get-ci-result for this environment, quoted in the issues
  gh_ci_result_flags=""
  case "$environment_suffix" in
    -cfk)        environment_label="ci_cfk";        issue_title_suffix=" (cfk)";         extra_labels=("cfk");           job_name_end_regex=" cfk ?$";        gh_ci_result_flags=" --environment cfk" ;;
    -podman)     environment_label="ci_podman";     issue_title_suffix=" (podman)";      extra_labels=("podman");        job_name_end_regex=" plaintext 🦭$"; gh_ci_result_flags=" --podman" ;;
    -cfk-podman) environment_label="ci_cfk_podman"; issue_title_suffix=" (cfk, podman)"; extra_labels=("cfk" "podman"); job_name_end_regex=" cfk 🦭$";       gh_ci_result_flags=" --environment cfk --podman" ;;
  esac
  issue_create_labels=()
  issue_edit_labels=()
  for extra_label in "${extra_labels[@]}"
  do
    issue_create_labels+=(--label "$extra_label")
    issue_edit_labels+=(--add-label "$extra_label")
  done
  is_podman_pass=""
  if [[ "$environment_suffix" == *podman ]]
  then
    is_podman_pass="true"
    saved_nb_total_tests=$nb_total_tests
    saved_nb_total_fail=$nb_total_fail
    saved_nb_total_success=$nb_total_success
  fi
  log "⏱️  Processing $environment_label results"

for test in $test_list
do
  nb_tests=0
  nb_fail=0
  nb_success=0
  nb_from_run_id=0
  cfk_placeholder=":cfk-${test}:"
  TEST_FAILED=()
  TEST_SUCCESS=()
  TEST_SKIPPED=()
  unset TEST_TOTAL_COUNT TEST_SKIPPED_COUNT TEST_FAILED_COUNT TEST_SUCCESS
  declare -A TEST_TOTAL_COUNT
  declare -A TEST_SKIPPED_COUNT
  declare -A TEST_FAILED_COUNT
  rm -f ${gh_msg_file}
  touch ${gh_msg_file}
  rm -f ${gh_msg_file_intro}
  touch ${gh_msg_file_intro}
  rm -f ${gh_msg_file_final}
  touch ${gh_msg_file_final}
  gh_issue_number=""
  # set again for each script below: when all the scripts of a test are skipped, the values of the previous
  # test must not be used to close its issue
  testdir=$(echo "$test" | sed 's/\//-/g')
  html_url=""
  if [ ! -d $test ]
  then
    # logwarn "####################################################"
    # logwarn "skipping test $test, not a directory"
    # logwarn "####################################################"
    continue
  fi
  # fully managed examples are not run with podman (see run-tests.sh): result files left from
  # older podman runs are stale and would re-create closed issues (#9173)
  if [ -n "$is_podman_pass" ] && [[ "$test" =~ ^ccloud/(fm-|fully-managed-|custom-connector-) ]]
  then
    continue
  fi
  # the nightly runs only the smoke list with cfk on podman (see run-tests.sh): result files of the other tests are stale
  if [ "$environment_suffix" == "-cfk-podman" ] && ! grep -v '^#' "${root_folder}/scripts/tests-cfk-podman-smoke.txt" | grep -qxF "$test"
  then
    continue
  fi
  log "################################"
  log "### 📁 ${test}"

  for script in ${test}/*.sh
  do
    script_name=$(basename ${script})
    if [[ "$script_name" = "stop.sh" ]]
    then
      continue
    fi

    # check for ignored scripts in scripts/tests-ignored.txt (whole line, like run-tests.sh: start.sh must not match a comment mentioning it)
    if grep -qxF "$script_name" ${root_folder}/scripts/tests-ignored.txt
    then
      log "####################################################"
      log "⏭ skipping $script_name in test $test"
      log "####################################################"
      continue
    fi

    # check for scripts containing "repro"
    if [[ "$script_name" == *"repro"* ]]
    then
      log "####################################################"
      log "⏭ skipping reproduction model $script_name in test $test"
      log "####################################################"
      continue
    fi

    connector_path=""
    if [[ "$test" == "connect"* ]]
    then
      # if it is a connector test, get connector_path
      docker_compose_file=$(grep "start-environment" "$script" |  awk '{print $6}' | cut -d "/" -f 2 | cut -d '"' -f 1 | tail -n1 | xargs)
      if [ "${docker_compose_file}" != "" ] && [ -f "${test}/${docker_compose_file}" ]
      then
        connector_path=$(grep "CONNECT_PLUGIN_PATH" "${test}/${docker_compose_file}" | grep -v KSQL_CONNECT_PLUGIN_PATH | cut -d "/" -f 5)
        # remove any extra comma at the end (when there are multiple connectors used, example S3 source)
        connector_path=$(echo "$connector_path" | cut -d "," -f 1)
      fi
    fi

    log "## 📄 ${script_name}"

    for image_version in $tags
    do
      let "nb_tests++"
      let "nb_total_tests++"
      image_version_no_dot=$(echo ${image_version} | sed 's/\.//g')
      TEST_TOTAL_COUNT[$image_version_no_dot]=$(( ${TEST_TOTAL_COUNT[$image_version_no_dot]:-0} + 1 ))
      time_day=""
      time_day_hour=""
      version=""
      release_date=""
      if [ "$connector_path" != "" ]
      then
        if [ "$connector_path" = "confluentinc-kafka-connect-jdbc" ]
        then
          if ! version_gt ${image_version} "5.9.0"
          then
            # for version less than 6.0.0, use JDBC with same version
            # see https://github.com/vdesabou/kafka-docker-playground/issues/221
            version=${image_version}
          else
            version=$(grep "$connector_path " $tmp_dir/README.txt | cut -d "|" -f 3 | sed 's/^[[:blank:]]*//;s/[[:blank:]]*$//')
            release_date=$(grep "$connector_path " $tmp_dir/README.txt | cut -d "|" -f 6 | sed 's/^[[:blank:]]*//;s/[[:blank:]]*$//')
          fi
        else
          version=$(grep "$connector_path " $tmp_dir/README.txt | cut -d "|" -f 3 | sed 's/^[[:blank:]]*//;s/[[:blank:]]*$//')
          release_date=$(grep "$connector_path " $tmp_dir/README.txt | cut -d "|" -f 6 | sed 's/^[[:blank:]]*//;s/[[:blank:]]*$//')
        fi
      fi
      if [ "$release_date" = "null" ]
      then
        release_date=""
      fi
      testdir=$(echo "$test" | sed 's/\//-/g')
      ci_file="${ci_folder}/${image_version}-${testdir}-${version}-${script_name}${environment_suffix}"
      ci_output_file="${ci_output_folder}/${image_version}-${testdir}-${version}-${script_name}${environment_suffix}.log"

      # most tests never ran on podman: without a result file, counting them would reuse
      # the status and html_url of the previous test, and open or close issues for nothing
      if [ -n "$is_podman_pass" ] && [ ! -f ${ci_file} ]
      then
        let "nb_tests--"
        let "nb_total_tests--"
        continue
      fi

      if [ -f ${ci_file} ]
      then
        last_execution_time=$(grep "$connector_path" ${ci_file} | tail -1 | cut -d "|" -f 2)
        status=$(grep "$connector_path" ${ci_file} | tail -1 | cut -d "|" -f 3)
        gh_run_id=$(grep "$connector_path" ${ci_file} | tail -1 | cut -d "|" -f 4)
        if [ -n "$run_id" ] && [ "$gh_run_id" = "$run_id" ]
        then
          let "nb_from_run_id++"
        fi
        
        if [ ! -f $tmp_dir/${gh_run_id}_1.json ]
        then
          # the jobs of the run, 100 per page (the API maximum), until a page that is not full: 1 to 3 calls for a
          # nightly run, instead of always 10 calls of 50 (about 11 s per run id, minutes in total)
          for i in {1..10}
          do
              # https://docs.github.com/en/rest/actions/workflow-jobs?apiVersion=2022-11-28#list-jobs-for-a-workflow-run
              jobs_url="https://api.github.com/repos/vdesabou/kafka-docker-playground/actions/runs/${gh_run_id}/jobs?per_page=100&page=${i}"
              curl_output=""
              for attempt in 1 2 3
              do
                  curl_output=$(curl -s -o $tmp_dir/${gh_run_id}_${i}.json -w %{http_code} -H "Accept: application/vnd.github+json" -H "X-GitHub-Api-Version: 2022-11-28"  -H "Authorization: Bearer $GH_TOKEN" "$jobs_url")
                  if [ "$curl_output" = "200" ]
                  then
                      break
                  fi
                  sleep 2
              done
              if [ "$curl_output" != "200" ]
              then
                  logerror "❌ curl request <$jobs_url> failed with error code $curl_output!"
                  cat "$tmp_dir/${gh_run_id}_${i}.json"
                  rm -f "$tmp_dir/${gh_run_id}_${i}.json"
                  break
              fi
              nb_jobs=$(jq '.jobs | length' "$tmp_dir/${gh_run_id}_${i}.json" 2>/dev/null)
              if [ "${nb_jobs:-0}" -lt 100 ]
              then
                  break
              fi
          done
        fi
        
        v=$(echo $image_version | sed -e 's/\./[.]/g')
        html_url=""
        # last regex without the CP version: run-tests.sh reuses the result of a fully managed connector test written with another CP version
        # one jq call over the pages of the run: the first regex that matches a job wins (it was up to 30 jq calls per script)
        job_pages=()
        for i in {1..10}
        do
          if [ -f "$tmp_dir/${gh_run_id}_${i}.json" ]
          then
            job_pages+=("$tmp_dir/${gh_run_id}_${i}.json")
          fi
        done
        if [ ${#job_pages[@]} -gt 0 ]
        then
          html_url=$(jq -rn --arg r1 "${v}.*${test}.*${job_name_end_regex}" --arg r2 "${v}.*${test}" --arg r3 "${test}.*${job_name_end_regex}" '
            [inputs | .jobs[]?] as $jobs
            | [$r1, $r2, $r3] | map(. as $re | [$jobs[] | select(.name | test($re)) | .html_url][0]) | map(select(. != null)) | .[0] // ""
          ' "${job_pages[@]}" 2>/dev/null)
        fi

        if [ "$html_url" = "" ] || [ "$html_url" = "null" ]
        then
          logerror "Could not retrieve job url! FIXTHIS: NOT Forcing re-run for next time..."
        fi
      else
        logerror "result_file: ${ci_file} does not exist !"
        continue
      fi

      if [ "$last_execution_time" != "" ]
      then
        if [[ "$OSTYPE" == "darwin"* ]]
        then
          time_day=$(date -r $last_execution_time "+%Y-%m-%d")
          time_day_hour=$(date -r $last_execution_time "+%Y-%m-%d %H:%M")
        else
          time_day=$(date -d @$last_execution_time "+%Y-%m-%d")
          time_day_hour=$(date -d @$last_execution_time "+%Y-%m-%d %H:%M")
        fi
      fi

      connector_version=""
      if [ "$version" != "" ]
      then
        if [ "$release_date" != "" ]
        then
          connector_version=" 🔢 Connector v$version (📅 release date $release_date)"
        else
          connector_version=" 🔢 Connector v$version"
        fi
      fi
      if [ "$status" == "failure" ]
      then
        let "nb_fail++"
        let "nb_total_fail++"
        TEST_FAILED_COUNT[$image_version_no_dot]=$(( ${TEST_FAILED_COUNT[$image_version_no_dot]:-0} + 1 ))
        TEST_FAILED[$image_version_no_dot]="[![CP $image_version](https://img.shields.io/badge/$nb_success/$nb_tests-CP%20$image_version-red)]($html_url)"
        echo -e "🔥 CP ${image_version}${connector_version} 🕐 ${time_day_hour} 📄 [${script_name}](https://github.com/vdesabou/kafka-docker-playground/blob/master/$test/$script_name) 🔗 $html_url\n" >> ${gh_msg_file}
        # not the whole log (public, and too long for an issue): a digest of the sanitized output, the job link above has
        # the rest and playground get-ci-result --logs digests it with an HTML report
        # sanitized again here: run-tests.sh sanitizes it before the upload, but not the files uploaded before
        if [ -f ${ci_output_file} ] && ! sanitize_ci_log "${ci_output_file}"; then
            logerror "❌ ${ci_output_file} could not be sanitized, its digest is not added to the GitHub issue"
            echo -e "🔒 Failure digest not included: the output could not be sanitized\n" >> ${gh_msg_file}
        elif [ -f ${ci_output_file} ]; then
            write_ci_failure_digest "${ci_output_file}" >> ${gh_msg_file}
        fi
        echo -e "📋 \`playground get-ci-result --test $test${gh_ci_result_flags} --logs\`\n" >> ${gh_msg_file}
        log "🔥 CP $image_version 🕐 ${time_day_hour} 📄 ${script_name} 🔗 $html_url"
      elif [[ "$status" = known_issue* ]]
      then
        let "nb_success++"
        let "nb_total_success++"
        known_issue_gh_issue_number=$(echo "$status" | cut -d "#" -f 2)
        TEST_SUCCESS[$image_version_no_dot]="[![CP $image_version](https://img.shields.io/badge/known%20issue-CP%20$image_version-orange)](https://github.com/vdesabou/kafka-docker-playground/issues/$known_issue_gh_issue_number)"
        
        echo -e "💀 known issue 🐞 [#${known_issue_gh_issue_number}](https://github.com/vdesabou/kafka-docker-playground/issues/${known_issue_gh_issue_number}) CP ${image_version}${connector_version} 🕐 ${time_day_hour} 📄 [${script_name}](https://github.com/vdesabou/kafka-docker-playground/blob/master/$test/$script_name) 🔗 $html_url\n" >> ${gh_msg_file}
        log "💀 known issue 🐞 [#${known_issue_gh_issue_number}](https://github.com/vdesabou/kafka-docker-playground/issues/${known_issue_gh_issue_number}) CP ${image_version}${connector_version} 🕐 ${time_day_hour} 📄 [${script_name}](https://github.com/vdesabou/kafka-docker-playground/blob/master/$test/$script_name) 🔗 $html_url"
      elif [ "$status" == "skipped" ]
      then
        let "nb_success++"
        let "nb_total_success++"
        TEST_SKIPPED_COUNT[$image_version_no_dot]=$(( ${TEST_SKIPPED_COUNT[$image_version_no_dot]:-0} + 1 ))
        TEST_SKIPPED[$image_version_no_dot]="[![CP $image_version](https://img.shields.io/badge/skipped-CP%20$image_version-lightgrey)]($html_url)"
        echo -e "⏭ SKIPPED CP ${image_version}${connector_version} 🕐 ${time_day_hour} 📄 [${script_name}](https://github.com/vdesabou/kafka-docker-playground/blob/master/$test/$script_name) 🔗 $html_url\n" >> ${gh_msg_file}
        log "⏭ SKIPPED CP $image_version 🕐 ${time_day_hour} 📄 ${script_name} 🔗 $html_url"
      else
        let "nb_success++"
        let "nb_total_success++"
        TEST_SUCCESS[$image_version_no_dot]="$html_url"
        echo -e "👍 CP ${image_version}${connector_version} 🕐 ${time_day_hour} 📄 [${script_name}](https://github.com/vdesabou/kafka-docker-playground/blob/master/$test/$script_name) 🔗 $html_url\n" >> ${gh_msg_file}
        # if [ -f ${ci_output_file} ]; then
        # echo -e "<details><summary>Logs</summary>" >> ${gh_msg_file}
        # echo -e "<pre>\n" >> ${gh_msg_file}
        # echo -e "<code>\n" >> ${gh_msg_file}
        # perl -pe 's/\e\[[0-9;]*[mGKH]//g; s/^-+$/###################################################################/' ${ci_output_file} >> ${gh_msg_file}
        # echo -e "\n</code>" >> ${gh_msg_file}
        # echo -e "</pre>\n" >> ${gh_msg_file}
        # echo -e "</details>\n" >> ${gh_msg_file}
        # fi
        log "👍 CP $image_version 🕐 ${time_day_hour} 📄 ${script_name} 🔗 $html_url"
      fi
    done #end image_version
  done #end script

  if [[ ! -n "$generate_for_kb" ]]
  then
    # GH issues
    if [ "$html_url" != "" ] && { [ -z "$is_podman_pass" ] || [ ${nb_tests} -gt 0 ]; }
    then
      MAX_SIZE=65000
      # Check if the file exists and is larger than the limit
      if [ -f "$gh_msg_file" ] && [ $(wc -c < "$gh_msg_file" | awk '{print $1}') -gt $MAX_SIZE ]
      then
          logwarn "✂️ log file $gh_msg_file exceeds $MAX_SIZE characters. Truncating..."
          # Keep only the first $MAX_SIZE bytes/characters and overwrite the file
          head -c $MAX_SIZE "$gh_msg_file" > "$gh_msg_file.tmp" && mv "$gh_msg_file.tmp" "$gh_msg_file"
      fi
      t=$(echo ${testdir} | sed 's/-/\//')
      title="🔥 ${t}${issue_title_suffix}"
      issue_number=$(get_open_issue_number "$title")
      log "Number of successful tests: $nb_success/${nb_tests}"
      # --close-fixed-issues-only: a failure of a targeted run (often a fix branch being tried) is left to the nightly CI
      if [ ${nb_fail} -gt 0 ] && [ -n "$gh_issues_available" ] && [ -z "$close_fixed_issues_only" ]
      then
        if [ -n "$skip_gh_issues" ]
        then
          # read-only: the badge links to the open issue, the nightly CI creates or comments it
          log "⏭️ --skip-gh-issues: GH issue with title $title not created nor commented"
        elif [ -z "$issue_number" ]
        then
          echo -e "🆕💥 New issue !\n" >> ${gh_msg_file_intro}
          cat ${gh_msg_file_intro} >> ${gh_msg_file_final}
          cat ${gh_msg_file} >> ${gh_msg_file_final}
          log "Creating GH issue with title $title"
          gh issue create --title "$title" --body-file "$gh_msg_file_final" --assignee vdesabou --label "new 🆕" "${issue_create_labels[@]}"
          refresh_open_issues
          issue_number=$(get_open_issue_number "$title")
        else
          echo -e "🤦‍♂️💥 Still failing !\n" >> ${gh_msg_file_intro}
          cat ${gh_msg_file_intro} >> ${gh_msg_file_final}
          cat ${gh_msg_file} >> ${gh_msg_file_final}
          log "GH issue with title $title already exist, adding comment..."

            gh issue view ${issue_number} --json labels 2>/dev/null | grep "CI ignore ⏭️" > /dev/null 2>&1
            if [ $? == 0 ]
            then
                log "🐛 Skipping as test has an opened GH issue (${issue_number} $title) with label 'CI ignore ⏭️'"
            else
                gh issue comment ${issue_number} --body-file "$gh_msg_file_final"
                gh issue edit ${issue_number} --add-label "CI failing 🔥" "${issue_edit_labels[@]}" --remove-label "new 🆕"
            fi
        fi
        gh_issue_number="$issue_number"
      fi
      if [ ${nb_tests} -gt 0 ] && [ ${nb_success} -eq ${nb_tests} ] && [ -n "$gh_issues_available" ] && [ -z "$skip_gh_issues" ]
      then
        # if all scripts in tests are now successful, close the issue
        issue_number=$(get_open_issue_number "$title")
        if [ -n "$issue_number" ] && [ -n "$run_id" ] && [ ${nb_from_run_id} -eq 0 ]
        then
          log "⏭️ GH issue #${issue_number} with title $title not closed: no result of this test comes from run $run_id"
        elif [ -n "$issue_number" ]
        then
          echo -e "👍✅ Issue fixed !\n" >> ${gh_msg_file_intro}
          cat ${gh_msg_file_intro} >> ${gh_msg_file_final}
          cat ${gh_msg_file} >> ${gh_msg_file_final}
          gh issue comment ${issue_number} --body-file "$gh_msg_file_final"
          log "Closing GH issue #${issue_number} with title $title"
          gh issue close ${issue_number}
        fi
      fi
    fi

    if [ -n "$is_podman_pass" ] || [ -n "$close_fixed_issues_only" ]
    then
      continue
    fi

    ci=""
    ci_cfk=""
    ci_nb_fail=0
    ci_nb_skipped=0
    ci_cfk_nb_fail=0
    ci_cfk_nb_skipped=0
    nb_image_versions=0
    for image_version in $tags
    do
      let "nb_image_versions++"
      image_version_no_dot=$(echo ${image_version} | sed 's/\.//g')
      total_count_for_version=${TEST_TOTAL_COUNT[$image_version_no_dot]:-0}
      skipped_count_for_version=${TEST_SKIPPED_COUNT[$image_version_no_dot]:-0}
      failed_count_for_version=${TEST_FAILED_COUNT[$image_version_no_dot]:-0}

      if [ "$failed_count_for_version" -gt 0 ]
      then
        gh_issue_number=$(echo $gh_issue_number|tr -d '\n')
        if [ "${gh_issue_number}" != "" ]
        then
          if [ "$environment_suffix" = "-cfk" ]
          then
            ci_cfk="$ci_cfk [![issue $gh_issue_number](https://img.shields.io/badge/$nb_success/$nb_tests-CP%20$image_version-red)](https://github.com/vdesabou/kafka-docker-playground/issues/$gh_issue_number)"
            let "ci_cfk_nb_fail++"
          else
            ci="$ci [![issue $gh_issue_number](https://img.shields.io/badge/$nb_success/$nb_tests-CP%20$image_version-red)](https://github.com/vdesabou/kafka-docker-playground/issues/$gh_issue_number)"
            let "ci_nb_fail++"
          fi
        else
          if [ "$environment_suffix" = "-cfk" ]
          then
            ci_cfk="$ci_cfk ${TEST_FAILED[$image_version_no_dot]}"
            let "ci_cfk_nb_fail++"
          else
            ci="$ci ${TEST_FAILED[$image_version_no_dot]}"
            let "ci_nb_fail++"
          fi
        fi
      elif [ "$total_count_for_version" -gt 0 ] && [ "$skipped_count_for_version" -eq "$total_count_for_version" ] && [ "${TEST_SKIPPED[$image_version_no_dot]}" != "" ]
      then
        if [ "$environment_suffix" = "-cfk" ]
        then
          ci_cfk="$ci_cfk ${TEST_SKIPPED[$image_version_no_dot]}"
          let "ci_cfk_nb_skipped++"
        else
          ci="$ci ${TEST_SKIPPED[$image_version_no_dot]}"
          let "ci_nb_skipped++"
        fi
      elif [ "${TEST_SUCCESS[$image_version_no_dot]}" != "" ]
      then
        if [ "$environment_suffix" = "-cfk" ]
        then
          ci_cfk="$ci_cfk [![CP $image_version](https://img.shields.io/badge/$nb_success/$nb_tests-CP%20$image_version-green)](${TEST_SUCCESS[$image_version_no_dot]})"
        else
          ci="$ci [![CP $image_version](https://img.shields.io/badge/$nb_success/$nb_tests-CP%20$image_version-green)](${TEST_SUCCESS[$image_version_no_dot]})"
        fi
      else
        logerror "TEST_SUCCESS, TEST_SKIPPED and TEST_FAILED are all empty !"
      fi
    done

    if [ "$environment_suffix" = "-cfk" ]
    then
      # cfk only runs connect/ examples (see run-tests.sh / ci.yml SKIP_JOB): for any other test there is
      # no -cfk result file, every image_version hits the "continue" above (nb_tests counts them, nb_success
      # does not), and ci_cfk stays empty. Requiring nb_success == nb_tests avoids a false "0/N cfk ok!" badge
      # (leaving ci_cfk empty, so no cfk badge is shown for a test cfk never ran).
      if [ ${nb_tests} -gt 0 ] && [ ${nb_success} -eq ${nb_tests} ] && [ ${ci_cfk_nb_fail} -eq 0 ] && [ ${ci_cfk_nb_skipped} -eq 0 ]
      then
        ci_cfk="[![CI_CFK ok](https://img.shields.io/badge/$nb_success/$nb_tests-cfk_ok!-green)]($html_url)"
      elif [ ${ci_cfk_nb_fail} -eq ${nb_image_versions} ]
      then
        ci_cfk="[![CI_CFK fail](https://img.shields.io/badge/$nb_success/$nb_tests-cfk_fail!-red)](https://github.com/vdesabou/kafka-docker-playground/issues/$gh_issue_number)"
      fi
    else
      if [ ${nb_tests} -gt 0 ] && [ ${nb_success} -eq ${nb_tests} ] && [ ${ci_nb_fail} -eq 0 ] && [ ${ci_nb_skipped} -eq 0 ]
      then
        ci="[![CI ok](https://img.shields.io/badge/$nb_success/$nb_tests-ok!-green)]($html_url)"
      elif [ ${ci_nb_fail} -eq ${nb_image_versions} ]
      then
        ci="[![CI fail](https://img.shields.io/badge/$nb_success/$nb_tests-fail!-red)](https://github.com/vdesabou/kafka-docker-playground/issues/$gh_issue_number)"
      fi
    fi
  fi

  if [ "$connector_path" != "" ]
  then
    version=$(grep "$connector_path " $tmp_dir/README.txt | cut -d "|" -f 3 | sed 's/^[[:blank:]]*//;s/[[:blank:]]*$//')
    owner=$(grep "$connector_path " $tmp_dir/README.txt | cut -d "|" -f 5 | sed 's/^[[:blank:]]*//;s/[[:blank:]]*$//')
    release_date=$(grep "$connector_path " $tmp_dir/README.txt | cut -d "|" -f 6 | sed 's/^[[:blank:]]*//;s/[[:blank:]]*$//')
    documentation_url=$(grep "$connector_path " $tmp_dir/README.txt | cut -d "|" -f 7 | sed 's/^[[:blank:]]*//;s/[[:blank:]]*$//' | sed 's/.*(\(.*\))/\1/')
    if [ "$release_date" = "null" ]
    then
      release_date="unknown"
    fi

    owner_badge=""
    if [ "$owner" != "" ]
    then
      if [[ "$owner" != *"Confluent"* ]]
      then
        ownerencoded=$(echo "$owner" | sed -e 's/ /%20/g')
        owner_badge="![owner](https://img.shields.io/badge/-$ownerencoded-blue)"
      fi
    fi
    
    versionencoded=$(urlencode $version)
    versionencoded=$(echo $versionencoded | tr "-" "_")
    release_date_encoded=$(urlencode $release_date)
    release_date_encoded=$(echo $release_date_encoded | tr "-" "_")
    connector_badge="[![version](https://img.shields.io/badge/v-$versionencoded%20($release_date_encoded)-pink)]($documentation_url)"

    # M1 Mac arm64 support
    arm64=""
    grep "${test}" ${root_folder}/scripts/arm64-support-with-emulation.txt > /dev/null
    if [ $? = 0 ]
    then
        arm64="![arm64](https://img.shields.io/badge/arm64-emulation%20required-orange)"
    fi

    grep "${test}" ${root_folder}/scripts/arm64-support-none.txt > /dev/null
    if [ $? = 0 ]
    then
        arm64="![arm64](https://img.shields.io/badge/arm64-not%20working-red)"
    fi

    if [ "$arm64" == "" ]
    then
        arm64="![arm64](https://img.shields.io/badge/arm64-native%20support-green)"
    fi

    if [ "$environment_suffix" = "" ]
    then
      sed -e "s|:${test}:|\&nbsp; $connector_badge $owner_badge $arm64 $ci ${cfk_placeholder} |g" \
          $content_file > $content_tmp_file
      cp $content_tmp_file $content_file
    else
      sed -e "s|${cfk_placeholder}|$ci_cfk|g" \
          $content_file > $content_tmp_file
      cp $content_tmp_file $content_file
    fi
  else
    arm64=""
    grep "${test}" ${root_folder}/scripts/arm64-support-with-emulation.txt > /dev/null
    if [ $? = 0 ]
    then
        arm64="![arm64](https://img.shields.io/badge/arm64-emulation%20required-orange)"
    fi

    grep "${test}" ${root_folder}/scripts/arm64-support-none.txt > /dev/null
    if [ $? = 0 ]
    then
        arm64="![arm64](https://img.shields.io/badge/arm64-not%20working-red)"
    fi

    if [ "$arm64" == "" ]
    then
        arm64="![arm64](https://img.shields.io/badge/arm64-native%20support-green)"
    fi

    if [ "$environment_suffix" = "" ]
    then
      sed -e "s|:${test}:|\&nbsp; $arm64 $ci ${cfk_placeholder} |g" \
          $content_file > $content_tmp_file
      cp $content_tmp_file $content_file
    else
      sed -e "s|${cfk_placeholder}|$ci_cfk|g" \
          $content_file > $content_tmp_file
      cp $content_tmp_file $content_file
    fi
  fi
done #end test_list
  if [ -n "$is_podman_pass" ]
  then
    nb_total_tests=$saved_nb_total_tests
    nb_total_fail=$saved_nb_total_fail
    nb_total_success=$saved_nb_total_success
  fi
done #end environment_suffix loop

if [ -n "$close_fixed_issues_only" ]
then
  log "✅ --close-fixed-issues-only: done, docs pages not generated"
  exit 0
fi

# remove placeholders of tests that have no CI result (not in the CI matrix), otherwise they are displayed as is
sed -E -e 's#:(ccloud|connect|environment|multi-data-center|other)/[A-Za-z0-9_./-]+:#\&nbsp;#g' $content_file > $content_file.tmp
mv $content_file.tmp $content_file

# Create docs/introduction.md
cat ./docs/introduction-header.md > ./docs/introduction.md
cat ./docs/introduction-footer.md >> ./docs/introduction.md

log "It's over Michael!"

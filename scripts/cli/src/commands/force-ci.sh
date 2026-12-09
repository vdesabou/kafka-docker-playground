tests="${args[tests]}"
ref="${args[--ref]}"
environment="${args[--environment]}"
engine="${args[--container-engine]}"

log "🔁 starting ci.yml on $ref with test_name \"$tests\" ($environment, $engine), ignoring the previous results of these tests"
if ! gh workflow run ci.yml --repo "$CI_RESULTS_REPOSITORY" --ref "$ref" \
    -f test_name="$tests" -f playground_environment="$environment" -f container_engine="$engine" -f force_run=true
then
    logerror "❌ could not start ci.yml on $ref (gh logged in with write access to $CI_RESULTS_REPOSITORY?)"
    exit 1
fi
sleep 5
gh run list --repo "$CI_RESULTS_REPOSITORY" --workflow ci.yml --branch "$ref" --event workflow_dispatch --limit 1 --json url -q '.[0].url'

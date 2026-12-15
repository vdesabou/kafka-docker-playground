---
name: kdp-ci-fix
description: |
  Investigate one failing kafka-docker-playground CI test in depth and fix it — resolve the 🔥 issue / test
  directory / GitHub Actions job, read the full job log, build the failure timeline (first failing run, CP and
  connector versions, commits since the last green run), classify the cause (example bug, CLI/environment
  regression, product regression, flaky timing, infra or third-party credentials), reproduce locally with the exact
  CI flags, fix it on a branch, and (after asking) open the issue + PR and verify it with a targeted CI run from the
  fix branch (plus throwaway debug branches when the failure only happens on CI). Use when the user types
  /kdp-ci-fix, or asks why a CI test / 🔥 issue is failing and to fix it.
---

# One CI failure, root cause and fix (`/kdp-ci-fix`)

Goes deep on **one** failure, with the user in the loop.

```text
/kdp-ci-fix 9056                                       # a 🔥 issue number (or its URL)
/kdp-ci-fix other/connect-secret-registry              # a test directory (finds its 🔥 issue)
/kdp-ci-fix connect/connect-hdfs3-sink --env cfk       # cfk | podman | cfk,podman (default plaintext/docker)
/kdp-ci-fix https://github.com/vdesabou/kafka-docker-playground/actions/runs/<run>/job/<job>
/kdp-ci-fix 9056 --no-local                            # logs + code only, no local run
```

**Ask the user** before opening the issue, before the PR (skill `kdp-contributing`), before closing an issue,
adding `CI ignore ⏭️` or pushing a debug branch. The targeted CI run that verifies the fix (step 8) is part of the
PR question, not a separate one: when the user agrees to the PR, dispatch it.

## Steps

### 1. Resolve the target

| Input | Resolve to |
| --- | --- |
| Issue number / URL | `gh issue view <n> --repo vdesabou/kafka-docker-playground --json title,body,comments,labels,state`. The title `🔥 <dir>[ (cfk\| podman\| cfk, podman)]` gives the directory and environment |
| Directory | `gh issue list --repo vdesabou/kafka-docker-playground --state all --search "🔥 <dir> in:title" --json number,title,state,labels` and pick the title matching the environment exactly |
| Job URL | `gh run view <run> --repo vdesabou/kafka-docker-playground --json jobs,headSha`. The job name is `<tag> 🚀 <test list> <environment>[ 🦭]` |

Note whether the issue has `CI ignore ⏭️` (CI skips it, so a fix will not be verified by the nightly run until the
label is removed) and whether the directory is still in a 🚀 line of `.github/workflows/ci.yml` (if not, the issue
is a close candidate, not a fix).

### 2. Get the full failure

**Start with one command.** It finds the latest occurrence, the right job, the full log, the failing section and
an ERROR/FATAL digest:

```bash
playground get-ci-result --test <dir> [--environment cfk] [--podman] --logs --max-findings 15
```

It also prints the run date and commit (`headSha`: was a recent fix already included?) and flags stale issues
(`the N script(s) … passed`, or `links run …, which has no '<env>' job running <dir>`). Use the manual steps below
only when you need more than its output.

1. Each CI-generated comment (and the body) is one failing occurrence. Its header line gives
   `CP <tag> 🔢 Connector v<x> (📅 release date …) 🕐 <date> 📄 <script> 🔗 <job url>`, followed by a folded
   `🔎 Failure digest` (the 30 lines before `RESULT: FAILURE`, then the distinct ERROR/FATAL records of the sanitized
   output) and the `playground get-ci-result … --logs` command (the issues are public: the full log stays behind the
   job link; older issues embed the whole log in `<code>`, some issues of December 2026 only the command). Several scripts can be listed (`👍` passed, `🔥` failed). Human comments ("Root cause: #x, fix in #y")
   are interleaved, so take the latest comment **that has a job URL**:

   ```bash
   gh issue view <n> --repo vdesabou/kafka-docker-playground --json body,comments \
     -q '[.body] + [.comments[].body] | map(select(test("/actions/runs/[0-9]+/job/[0-9]+"))) | last' \
     | grep -oE 'https://github.com/[^ )]*/actions/runs/[0-9]+/job/[0-9]+' | tail -1
   ```

2. **Check that it is the right job.** Issues often link a sibling job (another test list, or the `cfk` job).
   List the run's jobs and pick the one whose name contains the directory and ends with the environment:

   ```bash
   gh run view <run-id> --repo vdesabou/kafka-docker-playground --json jobs,headSha \
     -q '.headSha, (.jobs[] | select(.name | test("<dir>.* plaintext ?$")) | "\(.databaseId) \(.conclusion)")'
   # cfk: " cfk ?$"   podman: " plaintext 🦭$" / " cfk 🦭$"
   ```

3. Fetch the **full** log with the raw API. **Not `gh run view --job <id> --log`**: it truncates long jobs (112 KB /
   1,739 lines instead of 1.2 MB / 10,204 lines on job 113589742298, and the failing script was missing entirely).
   Strip the timestamps, then cut the failing script's section:

   ```bash
   mkdir -p /tmp/kdp-ci-fix/<n> && cd /tmp/kdp-ci-fix/<n>
   gh api --allow-escape-sequences repos/vdesabou/kafka-docker-playground/actions/jobs/<job-id>/logs \
     | sed -E 's/^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:.]+Z //' > job.log
   awk '/Executing <script> in dir <dir>/{p=1} p' job.log | sed -n '1,/RESULT: FAILURE for <script> in dir/p' > failing.log
   playground analyze logs -f failing.log --max-findings 15 --output-dir /tmp/kdp-ci-fix/<n>
   grep -n -B25 "RESULT: FAILURE for <script> (took" failing.log
   ```

   Run `analyze logs` on the stripped `failing.log`, not on raw `gh run view` output: its
   `<job name>\t<step>\t<timestamp>` prefix is longer than the 200 characters the digest scans for a log level,
   so every record would be missed.

   When the failure is a timeout or a hang (connector never reaches RUNNING, no records arrive) and you reproduce it
   locally, take thread dumps while it hangs:
   `playground analyze thread-dump -c connect --output-dir /tmp/kdp-ci-fix/<n>/threads` (deadlocks, threads stuck
   on the same frames across the 3 dumps).

4. Find the **first** real failure in that section: the lines just before `RESULT: FAILURE`, `❌` lines, the deepest
   `Caused by:`, compose/daemon errors (`Error response from daemon`), assertion messages from the script
   (`logerror`, `exit 1`). The `display-error-all` dump printed after a failure shows the container-side cause (for
   example a `ClassNotFoundException` in connect behind `connect REST API is still not ready`). **Ignore the noise**
   that also shows in passing runs: `Unable to submit events without credentials`,
   `Cluster link metadata topic creation failed`, telemetry errors.

### 3. Timeline: when did it start, and what changed

- From the issue comments: date of the first failure, and the CP tag / connector version at that time vs now. A
  new **connector release** just before the first failure points to a product regression. A new **CP tag**
  (default `TAG` in `scripts/utils.sh`, or the matrix `tag`) points to a CP regression.
- When the connector version changed between the last green run and the first red one, read what the new version
  changed (self-managed Confluent plugins):
  `playground connector-plugin changelog --connector-plugin confluentinc/<name> --from <green version> --to <red version>`
  (`--grep "<word of the error>"`). A dependency bump, a default that changed or a new validation often explains the
  failure on its own; quote the matching entry (version, `CC-xxxxx`) in the Timeline section, and use it to choose
  between "Example bug" (adapt the example to the new behaviour) and "Product regression".
- Same when the **CP tag** changed between the last green run and the first red one:
  `playground cp-changelog --from <green tag> --to <red tag> --component <component>` (`schema-registry`,
  `ksqldb`, `rest-proxy`, `kafka` for Kafka clients / Streams / Connect runtime, `common` for shared dependencies),
  then `--grep "<word of the error>"` across all components. The feeds cover the community components only (no
  Confluent Server, Control Center, Connect enterprise): no entry is not proof that nothing changed there.
- `gh run view <run> --json headSha` for the first failing run and for the last passing one (the last `👍`
  comment, or `curl -s https://kafka-docker-playground.io/content.md`).
- `git log --oneline <last-green-sha>..<first-red-sha> -- <dir> scripts/ environment/ .github/` shows the repo
  changes in between. Recent fixes cause regressions more often than you would expect.
- Same signature elsewhere?
  `gh issue list --repo vdesabou/kafka-docker-playground --state open --search "\"<distinctive error text>\" in:comments"`.
  If several 🔥 issues share it, it is one root cause: fix it once.

### 4. Classify

| Class | Typical evidence | Action |
| --- | --- | --- |
| Example bug | script assertion, wrong config key, compose error, image tag gone | fix the example |
| CLI / environment regression | started right after a commit in `scripts/` or `environment/`; several examples fail the same way | fix the CLI/environment (bashly) and check the other affected examples |
| Product regression | started with a new connector or CP version; passes with the previous `--connector-tag` / `--tag`; a `connector-plugin changelog` / `cp-changelog` entry matches | guard the example (`version_gt`, `exit 111` when the combination is unsupported), report it upstream, and say so |
| Timing / flaky | intermittent, `sleep N` followed by an assertion, consumer timeout | replace `sleep` with `playground container logs --wait-for-log`, `topic wait-for-records`, `db wait-for-rows`, `storage wait-for-objects` or a retry loop. Use `scripts/tests-retriable.txt` only when the flakiness is outside the repo's control |
| Infra / runner | disk space, apt/pull rate limit, runner image change | fix the workflow, or nothing if transient |
| Third-party / credentials | expired token, quota, account disabled, proven from the log | no code fix: `CI ignore ⏭️` (see "Issue actions"), **after asking** |
| cfk / podman specific | only the `(cfk)` / `(podman)` issue fails | reproduce with that engine/environment, fix the environment, add the `cfk` / `podman` label |

State the class with a confidence level (✅ confirmed / 🟡 likely / ❓ hypothesis) and the evidence.

### 5. Reproduce locally (skip with `--no-local`)

1. `playground status` (its 🤝 line names the checkout that started the containers; `--json`: `.other_checkouts`). If an environment is running that this skill did not start, ask before
   continuing (see "One Docker daemon, several sessions" in CLAUDE.md; agent mode refuses to start over another
   checkout's containers anyway).
2. Run exactly what CI runs (latest connector version, CI tag, CI environment):

   ```bash
   playground run -f "$PWD/<dir>/<script>.sh" --tag <CI tag> --environment <plaintext|cfk>
   ```

   For a product-regression check, run again with `--connector-tag <previous version>`. For podman, ask first:
   `playground switch-podman` / `switch-back` changes the user's engine.
3. On failure: `playground connector status`, `playground container logs -c connect --errors`,
   `playground container display-error-all`.
4. `ccloud/` examples need ccloud credentials and create billable resources, and the nightly CI shares the same
   cluster and connector names (cron at 18:17 and 06:17 UTC). Ask before running one, and avoid those windows. From
   a worktree, copy the main checkout's git-ignored `playground.ini` and `.ccloud/` in first (otherwise
   `bootstrap_ccloud_environment` sets out to create a new cluster), and delete the copies afterwards.
5. Linux-only behaviour (runner paths, `sudo`, cgroups) may not reproduce on macOS. Say so, and rely on the log plus
   a targeted CI run (step 8).

### 6. Fix on a branch

Use the main checkout when it is free: on `master`, nothing uncommitted but the `reproduction-models` pointer
(`git status --short`), no environment running from it (`playground status`). Otherwise use a git worktree
**under your home folder**, never under `/tmp`: Docker Desktop does not share `/private/tmp`, so
`playground bashly-reload` (which mounts the folder into the `dannyben/bashly` container) fails there with
`No such file or directory @ rb_sysopen - src/bashly.yml`.

```bash
git fetch -q origin
git checkout -b fix-<issue>-<slug> origin/master                                   # main checkout free
git worktree add -b fix-<issue>-<slug> "$HOME/<worktrees folder>/fix-<issue>-<slug>" origin/master   # otherwise
```

In a worktree, use its own CLI: `export PATH="<worktree>/scripts/cli:$PATH"` before running an example (otherwise
nested `playground` calls and docker compose use the main checkout's files), and regenerate with
**`./scripts/cli/playground bashly-reload`** (the `playground` on `PATH` regenerates the checkout it belongs to).

Follow the `CLAUDE.md` conventions: `PLAYGROUND_ENVIRONMENT` honoured, `playground` CLI rather than raw
`docker`/`curl`, version guards with `exit 111`, `log`/`logwarn`/`logerror`. Keep the change minimal: one root
cause, one PR. Re-run the example from the worktree when possible, plus `bash -n` on every edited script. If the
change is in the CLI: edit `scripts/cli/src/`, regenerate, and check that the generated diff only contains your
change.

### 7. Report, then ask

Write the report (to a file when your instructions ask for one, e.g. `claude-notes/ci-<dir-slug>-<issue>.md`):

```markdown
# CI: <dir> (<environment>) — <one-line failure>
## Symptom          — verbatim error lines (```text), job link, CP / connector versions
## Timeline         — first failure, last green (sha, date), what changed in between
## Root cause       — class + confidence + evidence (log lines, commit, code)
## Fix              — what the change does, files, why it is the minimal fix
## Verification     — local run result / CI run link / what could NOT be verified
## Other issues with the same signature
```

Right under the `#` title, add a table of contents: a bullet list of links to every `##` section, with GitHub-style anchors (lowercase, spaces become `-`, punctuation and emoji dropped: `## Root cause` → `#root-cause`).

Then show a short summary and **ask**: "Create issue `<title>` and PR, and verify it with a targeted CI run
(`<dirs>`, `<environment>`, `<engine>`)?", with the step 8 side effects in the same question. When the user agrees,
follow skill `kdp-contributing` (duplicate search, emoji title, labels, milestone on the issue, commit
`<title> #<n>`, PR body with `Fixes #<n>` and what was and was not verified). After the PR:

- comment once on the 🔥 issue(s): `Root cause: #<issue>, fix in #<pr>`
- leave `master` clean: `git checkout master` in the main checkout, or remove the worktree

### 8. Verify on CI from the branch

Every fix gets a targeted CI run from its branch, even when the local run passed: runner differences (Ubuntu
image, kernel, AppArmor, podman version) are exactly what local runs miss. Dispatch right after pushing, and list
the run links as unchecked boxes in the PR body. Then tick them, or say what failed.

- **Same engine and environment as the 🔥 issue**, with every directory involved (sibling examples with the same
  signature, variant scripts in the same folder: CI runs every `*.sh` in a folder).
- **Add one regression run** in the other main combination when the change touches shared files (plaintext docker
  for a cfk/podman fix, or the reverse).
- `test_name` accepts several space-separated directories (it becomes `🚀 <test_name>`). One explicit
  `gh workflow run` line per engine × environment: in zsh, a `for combo in …; set -- $combo` loop doesn't
  word-split.
- `run-tests.sh` always reruns a test whose last result is `failure`, or when what it runs changed since its last
  result (fingerprint of the script and the files of its folder it uses: a README, `config-<class>.*`, a comment or
  another script of the folder don't count). A regression run on a test that last **passed** and did not change is skipped
  (`✅ Skipping as test … has already been executed successfully`): start that run with
  `playground force-ci "<dir>" --ref <fix-branch> [--environment <env>] [--container-engine podman]` instead (the
  `force_run` input of `ci.yml`: the previous results of those tests are ignored).

```bash
gh workflow run ci.yml --repo vdesabou/kafka-docker-playground --ref <fix-branch> \
  -f test_name="<dir>" -f playground_environment=<plaintext|cfk> -f container_engine=<docker|podman>
gh run list --repo vdesabou/kafka-docker-playground --workflow ci.yml --branch <fix-branch> --limit 1
```

Side effects to mention in the question:

- the result is published to the `ci-results` branch, which feeds the badges and the website
- a ccloud test shares the cluster with the nightly runs

Wait for it with a background `gh run watch <run-id> --repo vdesabou/kafka-docker-playground --exit-status` (do
not poll), and check the job log for `RESULT: SUCCESS` of every target script (not `SKIPPED`). Then add the result
to the PR description and the report.

**Debug branch, before the fix exists.** When the cause can't be reproduced locally (Linux-only, runner image,
cfk+podman), don't guess. Ask once, then push a throwaway branch `debug-<issue>-<slug>` whose commit says "do not
merge". Make it print exactly the missing evidence (for example override a service `command:` with a small script,
or dump `kubectl logs` right after `start-environment`, so that the output shows even when the test passes), and
dispatch it. For a syscall error with no `errno`, run `apk add strace` / `apt-get install strace` in the pod and
`strace -f -e trace=%file`. Iterate on the same branch if needed.
Delete the branch locally and on GitHub once the fix PR exists. A helper `*.sh` placed in the example folder runs as
a test too: expect, and ignore, its `RESULT: FAILURE`.

## Issue actions

- **Close** a 🔥 issue (with a comment giving the reason and references) only when its test can never run again
  (removed from the `test_list` matrix, or skipped for that engine/environment), or when a merged fix covers it
  **and** a CI run that includes that fix (check `headSha`) has passed the failing script. Never because of an
  open, unmerged PR, and never right after your own branch run: it closes once the fix is merged and verified.
- **Comment** to link the root-cause issue / PR, once per root cause (check the existing comments first).
- **`CI ignore ⏭️`**, with a comment explaining why, only when the root cause is outside the repository's control
  (expired third-party credentials, cloud capacity) and that is proven from the logs. Never because a failure is
  unexplained, and never on an issue with an open fix PR. Never use the other reserved labels (`new 🆕`,
  `CI failing 🔥`).

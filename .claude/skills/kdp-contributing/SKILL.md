---
name: kdp-contributing
description: |
  Rules for contributing to kafka-docker-playground (vdesabou/kafka-docker-playground): creating a GitHub issue
  (emoji title, labels, monthly milestone), committing (what never to commit: reproduction-models, playground.ini,
  generated CLI / docs files), opening or updating a pull request, and how the docs website is generated from
  `docs/` (hand-written pages vs templates vs generated pages). Use before creating an issue, a commit, a branch
  or a pull request in this repository, and before editing anything under `docs/`.
---

# Contributing to kafka-docker-playground


The upstream repository is `vdesabou/kafka-docker-playground`. Track each feature or bug fix with a GitHub
issue and deliver it as a pull request linked to that issue.

- **Ask the user before creating an issue, and again before opening a PR** (or pushing new commits to an
  existing PR branch). Agreeing to one does not cover the next.
- **Avoid duplicates and redundant work.** Search first with
  `gh issue list --state all --search "<keywords>"`, and check `git log origin/master`, since the change may
  already be there.
- **Everything you write here is public.** Issue and PR titles and bodies, comments, commit messages and branch
  names describe the technical problem and the change, and nothing internal to a company or a customer:
  - no incident, ticket or case ids, and no links to private tools (chat, wiki, ticket, monitoring: Slack, Jira,
    Confluence, Zendesk…)
  - no internal account, project, subscription or tenant ids that are not already in the repository, no internal
    team or group names
  - no customer names or data (hostnames, topics, connector names, log lines): synthetic values only
  - no paths to local notes (`claude-notes/…`) or links to private repositories (`reproduction-models`)

  - no root-cause verdict on a Confluent product (connector, Confluent Platform, Confluent Cloud): describe the
    symptom and the playground change ("pin `metric.reporters` in the replicator example"), not "the plugin has a
    classloading bug". A product defect is tracked internally, and `known issue 🔖` is not used for one in a new
    issue

  Give the motivation in neutral terms ("static cloud keys are being phased out in favour of SSO") and use
  placeholders (`<account id>`). Check the text for these before `gh issue create`, `gh pr create`, `git commit`
  or `gh … comment`. Editing it afterwards is not enough: GitHub keeps every earlier version in the edit history.
- **Issue:**
  - Title: emoji prefix + short sentence, matching existing issues: `🐛 …` bug, `🧠 …` CLI improvement,
    `🧹 …` cleanup, `👾 Add … Fully Managed Connector example`, `⭐ …` big feature. Add a second emoji
    for the topic of the change after the type one (2 emojis max), e.g. `🐛⏱️ connector wait times out…`,
    `🐛🔐 sasl-ssl …`, `🧠📊 benchmark …`, `🧠📚 docs …`, `🧠🔍 find-example …`.
  - Labels: `enhancement ✨` for features and `bug 🐛` for fixes, written exactly like that (emoji
    included). Add `cfk` if the change is specific to the cfk environment. Never use `new 🆕`,
    `CI failing 🔥` or `CI ignore ⏭️`: they are reserved for CI-generated issues.
  - Milestone: the milestone of the current month, `MM-YYYY` (for example `10-2026`): `gh issue create --milestone "$(date +%m-%Y)"`. If it doesn't exist yet, create it first: `gh api repos/vdesabou/kafka-docker-playground/milestones -f title="$(date +%m-%Y)"`.
  - Body: a short, standalone description of the problem and the change.
- **Commit:** same title as the issue, ending with ` #<issue number>`. Commit only the files of the change:
  - never the private `reproduction-models` submodule
  - never `playground.ini`, `playground-run-history`, `.ccloud/`, `secrets.properties` or key files
  - never generated files: hand edits to `scripts/cli/playground`, or the untracked `docs/cli.md`, `docs/content.md`, `docs/playground *.md`… written by a local `update-docs` / `update-readme`.
    Regenerate them instead (see "Docs generation" below).
- **Pull request:**
  - Branch off `master` with a descriptive name (for example `fix-<issue>-<slug>`). Push to your fork if
    you don't have write access to the upstream repository.
  - Open it with `gh pr create --base master`, using the issue title. The body must contain
    `Fixes #<issue number>`.
  - Use the same labels as the issue, and no milestone (only the issue has one).
- **CI:** a new example only runs in CI once its directory is added to a 🚀 line of the `test_list` matrix
  in `.github/workflows/ci.yml` (see "CI" below).

## CI

`scripts/run-tests.sh` (see "Testing" in CLAUDE.md for its usage and exit codes) is what CI runs. Things to know:

- `scripts/tests-ignored.txt` — scripts never run by CI (helper scripts, broken examples).
- `scripts/tests-retriable.txt` — scripts retried on failure (flaky, e.g. kerberos/hdfs).
- **Each example is killed after `PLAYGROUND_TEST_TIMEOUT` (default `60m`, `120m` for the scripts that start `--environment ansible`)** by `run-tests.sh` (exit `124`, not retried), so a hung example no longer blocks its job until the 6 hours GitHub limit. In CI, the EXIT trap of `playground run` then deletes the fully managed connectors and the topics the run created (success, failure or timeout), except a topic that a connector of another job uses (the cluster is shared, and a few examples use the same topic names): `run-tests.sh` deletes those at the end of the job (`cloud-resources cleanup --recorded-topics-only`), podman nightly included.
- CI also auto-skips a test if a GitHub issue titled `🔥 <dir>` is open with the label `CI ignore ⏭️`.
- 🔥 issues are created, commented and closed by `playground update-readme` after the nightly. A run started with `test_name` only **closes** the 🔥 issue of a test whose scripts are all successful and at least one ran in that run (job `close-fixed-issues`); its failures never create or comment an issue.

CI (`.github/workflows/ci.yml`) runs nightly (cron) and on `workflow_dispatch` with optional `test_name` / `playground_environment` / `container_engine` / `force_run` inputs; `playground force-ci` / `scripts/launch-github-action.sh` trigger it. CI skips a test that already ran with the same versions and did not change: to verify a fix of an example, dispatch `ci.yml` on the fix branch with `test_name`, or with `playground force-ci <test> --ref <fix-branch>` (maintainers: `force_run`, the previous results of the test are ignored).

CI results: each test job stores one result line per script (`<connector path>|<epoch>|<status>|<run id>|<fingerprint>`) and its sanitized output, uploaded as `ci-results-*` / `ci-output-*` artifacts. The `publish-ci-results` job merges the results into the `ci-results` branch (one commit, no history, force-pushed; only files in the result format are accepted); `run-tests.sh` and `playground update-readme` read that branch, and `update-readme` gets the output of a failed test from the `ci-output-*` artifacts of its run (kept 30 days, the repository retention setting).

## Docs generation

The website is published from [`vdesabou/kafka-docker-playground-docs`](https://github.com/vdesabou/kafka-docker-playground-docs) (GitHub Pages on `main:/docs`, [Docsify](https://docsify.js.org)), but its **sources live in `docs/` of this repository**. `scripts/publish-docs.sh` copies `docs/` there. It runs from `update-docs.yml` (on every push to `master` touching `docs/**` or the CLI command tree `scripts/cli/src/{bashly.yml,commands/**.yml,flags/**}`), from the nightly `ci.yml` and from `update-changelogs.yml`. To publish everything now (content.md included, from the last CI results), use **Run workflow** on Update Docs: `gh workflow run update-docs.yml --repo vdesabou/kafka-docker-playground`.

| In `docs/` here | What it is |
| --- | --- |
| `how-to-use.md`, `how-it-works.md`, `reusables.md` and the `toolkit-*.md` pages it links to, `sessions.md`, `reports.md`, `claude-code.md`, `alfred.md`, `academy.md`, `legacy-java-producer.md`, `sidebar.md`, `_404.md`, `index.html`, `llms.txt`, `assets/` | hand-written pages: edit them here, in the same PR as the change they document |
| `content-template.md`, `introduction-header.md`, `introduction-footer.md` | templates: `playground update-readme --tags "<tag>"` turns them into `content.md`, `introduction.md` by scanning the example directories and CI results. The nightly CI runs it (and manages the 🔥 issues); a CI run started with `test_name` runs it with `--tests <test_name> --close-fixed-issues-only --run-id <run>` (job `close-fixed-issues`: only closes the 🔥 issues of the tests it fixed); `update-docs.yml` runs it with `--skip-gh-issues` (no podman passes, they only manage issues) when `content-template.md` or `update-readme.sh` changed since its last successful run (a run cancelled by a later merge is caught up by the next one), and on Run workflow. `introduction.md` is only the two introduction templates put together: `playground update-docs` builds it too, so a home page change is published in about a minute, without `update-readme` |
| *(not tracked)* `cli.md`, `index.md`, `playground <command>.md`, `cli-pages.js` | generated by `playground update-docs` from the CLI command tree (`scripts/cli/src/bashly.yml` + `src/commands/*.yml`) and `scripts/cli/docs-template/cli-template.md` |
| *(not tracked)* `changelog.md` | generated by `update-changelogs.yml` from closed milestones |

- Never commit the generated files here, and never edit hand-written pages in the docs repository: the next publication overwrites them there, and a page deleted or renamed here is deleted there too.
- Media stay in the docs repository: `videos/`, `images/` and the reports gallery `reports/`, together with the VHS `tapes/` and `scripts/generate-*.sh` that record them. The reports gallery (`docs/reports/`, `docs/images/reports/`) is regenerated and pushed there by `update-reports-gallery.yml` when a merged change touches an analyzer, a report, a sample or the commands that write them (a pull request gets a dry run, the reports as an artifact): no hand-run `generate-reports-gallery.sh` nor docs PR for it. A new sample in the gallery is still a line in that script (docs repository) plus its card in `docs/reports.md` here. Pages here reference them with relative paths (`images/x.png`, `videos/x.mp4`), so they only resolve on the website, not in a local `npx docsify-cli serve docs`.
- When a command or flag is renamed, grep `docs/*.md` for the old name and fix the hand-written pages in the same PR.


# 🤖 Claude Code

The repository is set up to be used with [Claude Code](https://docs.claude.com/en/docs/claude-code/overview), Anthropic's
agentic coding tool: you describe what you want ("reproduce this connector issue with SASL", "review PR 9293", "add an
example for the fully managed X connector", "what is wrong in this customer log bundle?") and Claude runs the playground for
you, following the same conventions as the maintainers.

Here, asked why a connector stopped writing, Claude checks it with the playground CLI and explains the root cause and the fix, without changing anything:

<video src="videos/claude-code.mp4" autoplay loop muted playsinline controls width="100%"></video>

What makes it work:

| Piece | Where | What it does |
|---|---|---|
| Project guide | [`CLAUDE.md`](https://github.com/vdesabou/kafka-docker-playground/blob/master/CLAUDE.md) | Loaded at the start of every session, so kept short (~15 KB): how examples, environments and the CLI work, an index of the command families, the hard rules, how to test. The details load on demand from skills and from the [command catalog](/which-command.md) |
| Skills | [`.claude/skills/`](https://github.com/vdesabou/kafka-docker-playground/tree/master/.claude/skills) | Step-by-step playbooks for recurring tasks (below) |
| Agent-friendly CLI commands | [CLI](/cli.md) | One bounded, non-interactive call answers the common questions (see [below](/claude-code?id=%f0%9f%a5%87-agent-friendly-commands)); `playground find-command "<question>"` finds the right one |
| Permissions | [`.claude/settings.json`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/settings.json) | Read-only commands (`playground find-command`, `status`, `connector status`, `connector flow`, `container logs`, `analyze logs`…) run without asking; everything else asks first |
| Hooks | [`.claude/hooks/`](https://github.com/vdesabou/kafka-docker-playground/tree/master/.claude/hooks) | Block the mistakes that cost the most, whatever the prompt says (see "What Claude will and won't do" below), and check each edit (CLI regeneration, actionlint, agent docs) |
| Agent mode of the CLI | `CLAUDECODE=1`, set by Claude Code | Logs are not followed, no editor, no clipboard, and an environment is never started over the containers of another checkout (another session) |
| Agent docs check | [`scripts/check-agent-docs.sh`](https://github.com/vdesabou/kafka-docker-playground/blob/master/scripts/check-agent-docs.sh) | Fails (in CI too) when a `playground` command or flag quoted in `CLAUDE.md`, `AGENTS.md`, a skill or the command catalog (or a command of the family table of `CLAUDE.md`) no longer exists, or when a skill is missing from the tables |
| Other agents | [`AGENTS.md`](https://github.com/vdesabou/kafka-docker-playground/blob/master/AGENTS.md) | Codex, Cursor, GitHub Copilot… read it: it points them to `CLAUDE.md`, the skills (plain Markdown playbooks) and `PLAYGROUND_AGENT=1` |

## 🚀 Getting started

1. [Install Claude Code](https://docs.claude.com/en/docs/claude-code/setup) (terminal, VS Code / JetBrains extension or desktop app).
2. Start it from the root of your clone, so that `CLAUDE.md`, the skills and the settings are picked up:

   ```bash
   cd kafka-docker-playground
   claude
   ```

3. Ask in plain language. Claude picks the right skill by itself, or you can call one explicitly with `/<skill name>`:

   ```text
   > why is my connector not working?
   > /kdp-pr-review 9293
   > /kdp-xstream-report ~/Downloads/orclcdc_diag_20261013_0912.html
   ```

> [!TIP]
> Running an example (`playground run`) stops the example that is currently running. If you want to keep your
> environment, say so in your request (the `kdp-new-example` skill checks `playground status` and asks before running).

## 🧩 Skills

Skills are Markdown playbooks in `.claude/skills/<name>/SKILL.md`. Claude Code loads their description, uses one when your
request matches it, and follows its steps. They are versioned with the repository, so everyone gets the same ones.

| Skill | Use it to | Call it |
|---|---|---|
| [`kdp-new-example`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/skills/kdp-new-example/SKILL.md) | add a self-managed (`connect/`) or fully managed (`ccloud/fm-*`) connector example | "add an example for the fully managed Zendesk Source connector", `/kdp-new-example` |
| [`kdp-pr-review`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/skills/kdp-pr-review/SKILL.md) | review a PR or your local diff against the repository rules | `/kdp-pr-review 9293`, "review my changes before I open a PR" |
| [`kdp-playground-cli`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/skills/kdp-playground-cli/SKILL.md) | add or change a `playground` command, flag or help text | "add a `--sort-by-size` flag to playground topic list" |
| [`kdp-benchmark`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/skills/kdp-benchmark/SKILL.md) | measure or compare the throughput of a connector, write a `benchmark-load.bash` load | "is version 10.8 of the JDBC sink slower than 10.7?", `/kdp-benchmark` |
| [`kdp-xstream-report`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/skills/kdp-xstream-report/SKILL.md) | analyze an Oracle XStream CDC diagnostics report and write the summary | `/kdp-xstream-report <orclcdc_diag.html>`, "why is my XStream connector idle? here is the report" |
| [`kdp-bump-cp-version`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/skills/kdp-bump-cp-version/SKILL.md) | update the default CP version: images check, `scripts/utils.sh`, CI matrix, docs, CLI regeneration, smoke test | `/kdp-bump-cp-version 8.4.0`, "CP 8.5.0 is out, make it the default" |
| [`kdp-commands`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/skills/kdp-commands/SKILL.md) | pick the `playground` command that answers a question (`find-command`, the [command catalog](/which-command.md), the deep dives) before grepping or reading raw logs | used by itself; "is there a command that shows which task does all the work?" |
| [`kdp-repro-model`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/skills/kdp-repro-model/SKILL.md) | create, verify (`repro assert`, `repro bisect`), export and import reproduction models | "reproduce this DLQ issue with the HTTP sink" |
| [`kdp-ci-fix`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/skills/kdp-ci-fix/SKILL.md) | find the root cause of one failing CI test (🔥 issue) and fix it: full job log, timeline, classification, local reproduction, fix, targeted CI run from the branch | `/kdp-ci-fix 9056`, "why is connect/connect-hdfs3-sink failing on cfk?" |
| [`kdp-contributing`](https://github.com/vdesabou/kafka-docker-playground/blob/master/.claude/skills/kdp-contributing/SKILL.md) | the issue, commit, pull request and docs rules of the repository | used by itself before an issue or a PR |

### 👾 kdp-new-example

Adds a new example the way reviewers expect it, so that it runs in CI on the first try:

- starts from the closest existing example (same connector family, same auth)
- the exact `source ${DIR}/../../scripts/utils.sh` line, `PLAYGROUND_ENVIRONMENT`, version guards with `exit 111` for
  unsupported Confluent Platform / connector versions
- `stop.sh`, `README.md`, the entry in the docs content page, credentials wired into CI, the 🚀 line of the CI matrix,
  cleanup of the external resources (buckets, databases, cloud connectors)
- runs it once until it ends with `✅ RESULT: SUCCESS`
- asks before creating the issue and the pull request

```text
> /kdp-new-example add the fully managed Salesforce Bulk API 2.0 Sink connector
```

### 🔎 kdp-pr-review

Complements a generic code review with the rules specific to this repository: the `utils.sh` source line,
`PLAYGROUND_ENVIRONMENT`, `playground` commands instead of raw `docker` / `curl` / `kafka-*`, `exit 111`, no hand edits to
generated files (`scripts/cli/playground`, `docs/content.md`…), bashly regeneration, CI matrix entry for new examples, no
secrets or `playground.ini` committed, issue / PR conventions.

It prints a table, most important first (🔴 must fix / 🟠 should fix / 🟢 nit, `file:line`, rule, fix) and a verdict. It
posts it on the PR only after you approve the text, and never approves or merges.

```text
> /kdp-pr-review 9293
> review my working tree before I open a PR
```

### 🧠 kdp-playground-cli

The `playground` CLI is generated by [bashly](https://bashly.dev): this skill keeps Claude from editing the generated
`scripts/cli/playground` and walks it through the real loop: declare the command or flag in `scripts/cli/src/commands/<command>.yml` (the command
tree is split one file per top-level command, with the flags shared by several commands in `scripts/cli/src/flags/`),
implement it in `scripts/cli/src/commands/<command>/<subcommand>.sh`, regenerate with `playground bashly-reload` (Docker
needed), check `--help`, a success and an error path, and commit the source with the regenerated files.

```text
> add a --sort-by-size flag to playground topic list
```

### 🏎️ kdp-benchmark

Drives [`playground connector benchmark`](/playground%20connector%20benchmark): drain or steady mode, the load shapes
(bulk, small transactions, update, delete), several plugin versions compared in one run, parallel sessions, fully managed
connectors. When a source example has no load yet, or a reproduction model needs a table of its own, it writes the
`benchmark-load.bash` with the shared helpers and its contract (stop at a batch boundary, print `BENCHMARK_BATCH`).

```text
> is version 10.8 of the JDBC sink slower than 10.7?
> add a benchmark load to the orders table of my reproduction model
```

See [Benchmark a connector](/toolkit-performance?id=⏱️-benchmark-a-connector) for the command itself.

### 🅾️ kdp-xstream-report

For the [Oracle XStream CDC Source connector](https://docs.confluent.io/kafka-connectors/oracle-xstream-cdc-source/current/overview.html):
runs [`playground analyze oracle-xstream-report`](/playground%20analyze%20oracle-xstream-report) on the `orclcdc_diag.sql`
report(s) for the findings with their exact values, checks them against the report, correlates with the connector logs,
config and source code, and writes a technical summary, the next steps with the SQL to run, and a customer-friendly summary.
It knows the traps (latency on an idle database, spills of large transactions are expected, a paused connector keeps the
outbound server attached…).

```text
> /kdp-xstream-report ~/Downloads/orclcdc_diag_20261013_0912.html
> /kdp-xstream-report compare orclcdc_diag_day1.html and orclcdc_diag_day2.html
```

To see what it works with without a report: `playground analyze oracle-xstream-report --sample synthetic_failures`.

### 🧭 kdp-commands

Used by itself, before Claude greps the repository, reads raw logs or types a raw `docker`, `curl` or `kafka-*` command.
It asks [`playground find-command`](/playground%20find-command) first (the best 5 commands for a question, with their usage
and deep dive), then reads `playground <command> --help`, the [command catalog](/which-command.md) (🥇 question → command,
"Good to know" gotchas, 🥈 raw command → `playground`) and the matching [deep dive](/deep-dives.md) for a "why does X
behave like this" question. When you add a command, it reminds you to add its row to the catalog, so that
`find-command` finds it.

```text
> is there a command that shows which task does all the work?
> how do I see what is in the dead letter queue?
```

### 🧪 kdp-repro-model

Creates and maintains [reproduction models](/deep-dive-reproduction-models.md): always scaffolded with
`playground repro bootstrap -f <example> -d "<case number> <description>" --no-run` (never a hand-written script), then
the scenario built from the customer config, the 🎯 expected / 💥 actual / 🩹 status header, a verdict at the end with
`playground repro assert` (reproduced or not, with the versions), `playground repro bisect` to find the version where
the verdict changes, and `repro export` / `repro import` bundles to share it. The secret scan (`playground repro check`,
also a pre-commit hook) keeps credentials and customer data out of the models.

```text
> reproduce this DLQ issue with the HTTP sink, the customer config is in ~/Downloads/connector.json
> find the version of the JDBC source where this stopped failing
```

### ⬆️ kdp-bump-cp-version

Updates the default Confluent Platform version (`TAG`): checks that the images are published for amd64 and arm64 and
that the release has a changelog, changes the `# default tag` line of `scripts/utils.sh`, the `tag:` matrices of the CI,
the docs and the deep-dive lab pinned on the default, regenerates the CLI, runs one example as a smoke test, and asks
before opening the "👾⬆️ Upgrade playground to default CP &lt;version&gt;" issue and pull request.

```text
> /kdp-bump-cp-version 8.4.0
> CP 8.5.0 is out, make it the default
```

### 🚑 kdp-ci-fix

Goes deep on one failing CI test, from a 🔥 issue, a test directory or a job URL. It reads the full job log with
[`playground get-ci-result --logs`](/playground%20get-ci-result) (the right job of the run, the failing section, a digest),
builds the timeline (first failing run, last green run, what changed in between: commits, connector release
notes, CP changelog), classifies the cause (example bug, CLI or environment regression, product regression, flaky
timing, runner, third-party credentials) with a confidence level, reproduces it locally with the CI flags, fixes it on
a branch, and asks before opening the issue and the pull request. Every fix is then verified by a targeted CI run from
its branch; when the failure only happens on CI, a throwaway debug branch prints the missing evidence first.

```text
> /kdp-ci-fix 9056
> why is connect/connect-hdfs3-sink failing on cfk? fix it
```

### 🤝 kdp-contributing

Used by itself before an issue, a commit, a branch, a pull request or a change under `docs/`: duplicate search, issue
titles with two emojis (type, then topic), labels and the monthly milestone, what never goes in a commit (the
`reproduction-models` submodule, `playground.ini`, credentials, hand edits of generated files), how CI runs and
verifies a fix, and which pages of `docs/` are hand-written, templates or generated. Claude always asks before
creating an issue and again before opening a pull request.

## 🔒 Internal skills (Confluent employees only)

> [!WARNING]
> This section is **only for Confluent employees**. The skills below are not in the public repository: they live in the
> private `confluentinc/kafka-docker-playground-internal` repository (the `reproduction-models` submodule) because they
> rely on Confluent internal systems. Installing them requires access to that repository.

They are packaged as the `kdp-support` [Claude Code plugin](https://docs.claude.com/en/docs/claude-code/plugins) in that repository:

| Skill | Use it to | Call it |
|---|---|---|
| `kdp-case` | investigate a support case end to end: ticket context, customer log bundles, fully managed connector checks (read-only), connector code at the exact version, known issues, a minimal reproduction model, and a note with root cause, evidence and a draft customer reply | `/kdp-case <ticket number>`, "investigate ticket 368735" |
| `kdp-kb` | review a knowledge-base article or draft claim by claim against the connector code, docs, release notes and the KB content standards, and propose a corrected article; or create a new standards-compliant article from a case, with a paste-ready HTML version | `/kdp-kb <KB url \| file>`, `/kdp-kb --find "<error message>"`, `/kdp-kb --create --ticket <n>` |
| `kdp-runbook` | review or create an internal GTS troubleshooting runbook or triage page (Confluence): create-vs-improve decision against the existing runbooks, every log pattern, command and version branch verified, GTS runbook standards checked, a paste-ready Confluence body plus the triage page row, and (after you confirm) the Knowledge Task and an unpublished draft page | `/kdp-runbook <Confluence URL>`, `/kdp-runbook --find "<error message>"`, `/kdp-runbook --create <case note>` |

The Confluent Claude Code policy only allows approved plugin marketplaces (`/plugin marketplace add` fails with
`blocked by enterprise policy`), so link the skills into your personal skills folder instead, once, from the root of
your clone:

```bash
git submodule update --init --remote reproduction-models
mkdir -p ~/.claude/skills
for s in kdp-case kdp-kb kdp-runbook; do
  ln -sfn "$PWD/reproduction-models/claude-plugins/kdp-support/skills/$s" ~/.claude/skills/$s
done
```

Then start a new Claude Code session from the root of your clone. The links point at your submodule checkout, so
`git submodule update --remote reproduction-models` is all it takes to get new versions. Prerequisites, usage, uninstall
and how to contribute are in the plugin README, at `reproduction-models/claude-plugins/kdp-support/README.md`.

## 🥇 Agent-friendly commands

`CLAUDE.md` tells Claude to use these before grepping the repository or reading raw logs. They are just as useful by hand. Not sure which one? Ask:

```bash
playground find-command "why does one task do all the work"
```

The full list is in [Which command do I need?](/which-command.md). The most common ones:

| Question | Command |
|---|---|
| which command answers my question? | [`playground find-command "<question or symptom>"`](/playground%20find-command) |
| is there an example that does X? | [`playground find-example "oracle cdc ssl"`](/playground%20find-example) |
| what is running? | [`playground status`](/playground%20status) (`--json`: verdict, problems with their next step, containers of another checkout, connectors, faults) |
| is the cluster healthy? a broker down, under-replicated or offline partitions? | [`playground broker health`](/playground%20broker%20health) |
| why is this connector not working? | [`playground connector diagnose`](/playground%20connector%20diagnose) |
| why did it fail? | [`playground container logs -c connect --errors`](/playground%20container%20logs) |
| what is failing in these logs / this bundle? | [`playground analyze logs -f <file\|folder\|zip>`](/playground%20analyze%20logs) |
| stuck, slow, GC, heap? | [`playground analyze thread-dump`](/playground%20analyze%20thread-dump), [`gc-logs`](/playground%20analyze%20gc-logs), [`heap-dump`](/playground%20analyze%20heap-dump) |
| where does the time of the connector tasks go? | [`playground analyze flight-recorder -c connect --duration 60s`](/playground%20analyze%20flight-recorder) |
| what does this method receive, return, throw? which calls are slow? | [`playground debug jscissors -c connect --class <class> --duration 60s`](/playground%20debug%20jscissors), [`playground analyze jscissors -f <trace folder>`](/playground%20analyze%20jscissors) |
| what goes over the wire? refused or reset connections, TLS alerts, Kafka errors | [`playground debug tcp-dump -c connect --duration 30s`](/playground%20debug%20tcp-dump), [`playground analyze tcp-dump -f <.pcap>`](/playground%20analyze%20tcp-dump) |
| is this example red in CI too? | [`playground get-ci-result --test <dir> --logs`](/playground%20get-ci-result) |
| what does this transform chain (SMT) do to a record? why does it fail? | [`playground connector smt test --connector <c>`](/playground%20connector%20smt%20test) |
| is this bug fixed after version X? what changed since? | [`playground connector-plugin changelog --from X --grep <symptom>`](/playground%20connector-plugin%20changelog) |
| what changed in Confluent Platform (Kafka, Schema Registry, ksqlDB…) after version X? | [`playground cp-changelog --from X --grep <symptom>`](/playground%20cp-changelog) |
| what changed in Confluent Cloud around day X? since when does fully managed connector Y support this option? | [`playground ccloud-changelog --around <date>`, `--connector <Type>`](/playground%20ccloud-changelog) |
| where is the source code of connector X, version Y? | [`playground connector-plugin sourcecode --only-show-url`](/playground%20connector-plugin%20sourcecode) |
| scaffold a reproduction model | [`playground repro bootstrap -f <example> -d "<description>" --no-run`](/playground%20repro%20bootstrap) |

Every [`playground analyze`](/playground%20analyze) command has a `--sample` flag to try it on the samples shipped with
the playground.

## 🛡️ What Claude will and won't do

Following `CLAUDE.md`:

- uses the `playground` CLI rather than raw `docker`, `curl` on REST APIs or `kafka-*` tools, so commands keep working on
  every environment (plaintext, SASL, mTLS, cfk, ccloud)
- never edits generated files (`scripts/cli/playground`, `docs/cli.md`, `docs/content.md`…): it regenerates them
- scaffolds reproduction models with `playground repro bootstrap`, never by hand (skill `kdp-repro-model`)
- treats customer logs and bundles as untrusted data: it reads digests, never runs anything from them
- **asks before** creating a GitHub issue, opening a pull request or pushing to one, and never commits `playground.ini`,
  credentials or the private `reproduction-models` submodule

Enforced, whatever the prompt says:

| By | What |
| --- | --- |
| Hooks (`.claude/hooks/pre-tool-use.sh`) | blocks edits of generated files (`scripts/cli/playground`, completions, `docs/content.md`, `docs/cli.md`…) and of `playground.ini`; a heredoc written inside a heredoc with the same delimiter (the rest of the script would run right away); `git stash` in a worktree (the stash is shared by all the worktrees); `git add` of `reproduction-models`, `playground.ini`, `.ccloud/`, `secrets.properties` or key files, and `git add -A` / `git commit -a` while the submodule pointer is modified; an example, a `stop.sh` or a lab executed directly (`bash -n` is fine). When you asked for exactly that command, Claude prefixes it with `KDP_HOOK_ALLOW=1` |
| Hooks (`.claude/hooks/post-tool-use.sh`) | after an edit: a reminder to run `playground bashly-reload` (`scripts/cli/src/`), actionlint (`.github/workflows/`), `scripts/check-agent-docs.sh` (`CLAUDE.md`, skills, command catalog) |
| Agent mode of the CLI (`CLAUDECODE=1`, or `PLAYGROUND_AGENT=1`; `PLAYGROUND_AGENT=0` turns it off) | `container logs` / `connector logs` don't follow; no editor, no clipboard copy; `repro bootstrap` implies `--no-run`; `playground run` refuses an example of another checkout (run that checkout's `scripts/cli/playground`); `run` and `start-environment` refuse to start over the containers of another checkout, `container-kill-all-before-run` becomes a plain `playground stop`, and `stop` leaves the CFK port-forwards of another session alone. `PLAYGROUND_ALLOW_OTHER_SESSION_STOP=1` goes ahead anyway |

The hooks are tested by `.claude/hooks/test-hooks.sh`, run in CI with `scripts/check-agent-docs.sh`
(workflow `check-agent-docs.yml`).

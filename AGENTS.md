# AGENTS.md

Guidance for AI coding agents (Codex, Cursor, GitHub Copilot, Gemini…) working in this repository.

**Read [`CLAUDE.md`](CLAUDE.md): it is the project guide for every agent, not only Claude Code.** The essentials:

- **Find the `playground` command first**: `playground find-command "<question or symptom>"` (the catalog is
  [`docs/which-command.md`](docs/which-command.md)). Use the `playground` CLI, not raw `docker`, `curl` on REST APIs
  or `kafka-*` tools.
- **One Docker daemon is shared by several sessions**: check `playground status` (🤝: another checkout's containers) before `playground run`, never kill
  containers you didn't start, never execute an example or a lab to check it (`bash -n` instead).
  Export `PLAYGROUND_AGENT=1` so that the CLI behaves for an agent (no log follow, no editor, no clipboard, no stop of
  another checkout's containers); Claude Code sets it implicitly with `CLAUDECODE=1`.
- **`scripts/cli/playground` is generated** by bashly: edit `scripts/cli/src/`, then `playground bashly-reload`.
- **Playbooks** for recurring tasks (new example, CLI change, PR review, reproduction model, benchmark…) are Markdown
  files in [`.claude/skills/<name>/SKILL.md`](.claude/skills/README.md): read the matching one before starting.
- **Ask before** creating a GitHub issue, opening a pull request or pushing to one. Never commit the
  `reproduction-models` submodule, `playground.ini`, `playground-run-history`, `.ccloud/`, `secrets.properties` or
  key files.

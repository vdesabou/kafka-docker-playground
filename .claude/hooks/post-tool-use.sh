#!/bin/bash
# Claude Code PostToolUse hook of kafka-docker-playground (wired in .claude/settings.json), after Edit / Write.
#
# - scripts/cli/src/**            : reminds to regenerate the CLI (the edit does nothing until bashly-reload)
# - .github/workflows/*.yml       : runs actionlint (docker), and shows its findings to the agent
# - CLAUDE.md, AGENTS.md, skills, which-command.md, claude-code.md : runs scripts/check-agent-docs.sh (commands and flags that don't exist)
#
# Exit code 2 shows stderr to the agent (the edit is already done); a JSON additionalContext adds a reminder.
#
# Test: echo '{"tool_name":"Edit","tool_input":{"file_path":"'$PWD'/scripts/cli/src/commands/run.sh"}}' | .claude/hooks/post-tool-use.sh

command -v jq > /dev/null 2>&1 || exit 0

input=$(cat)
file=$(jq -r '.tool_input.file_path // .tool_input.notebook_path // empty' <<< "$input")
[ -z "$file" ] && exit 0
# physical paths on both sides (/var -> /private/var on macOS, symlinked clones)
dir=$(cd "$(dirname "$file")" 2> /dev/null && pwd -P) || exit 0
root=$(git -C "$dir" rev-parse --show-toplevel 2> /dev/null)
[ -z "$root" ] && exit 0
rel="${dir#"$root"}/$(basename "$file")"
rel="${rel#/}"

remind () {
  jq -n --arg msg "$1" '{hookSpecificOutput: {hookEventName: "PostToolUse", additionalContext: $msg}}'
  exit 0
}

case "$rel" in
  scripts/cli/src/*)
    remind "kafka-docker-playground: $rel is a source of the generated CLI. Before testing or committing, regenerate it from this checkout: (cd $root && ./scripts/cli/playground bashly-reload), and commit scripts/cli/playground with the source (skill kdp-playground-cli)."
    ;;
  .github/workflows/*.yml|.github/workflows/*.yaml)
    if command -v docker > /dev/null 2>&1 && docker info > /dev/null 2>&1
    then
      limit=(); command -v timeout > /dev/null 2>&1 && limit=(timeout 120)
      out=$(cd "$root" && "${limit[@]}" docker run --rm -v "$root:/repo" -w /repo rhysd/actionlint:latest -no-color "$rel" 2>&1)
      rc=$?
      if [ $rc -eq 1 ]
      then
        echo "actionlint found problems in $rel (fix them before committing):" >&2
        echo "$out" | head -40 >&2
        exit 2
      fi
      exit 0
    fi
    remind "kafka-docker-playground: docker is not available, so actionlint did not check $rel. Run it before committing: docker run --rm -v \"\$PWD:/repo\" -w /repo rhysd/actionlint:latest $rel"
    ;;
  CLAUDE.md|AGENTS.md|.claude/skills/*|docs/which-command.md|docs/claude-code.md)
    if [ -x "$root/scripts/check-agent-docs.sh" ]
    then
      out=$("$root/scripts/check-agent-docs.sh" 2>&1)
      if [ $? -ne 0 ]
      then
        echo "scripts/check-agent-docs.sh fails after this edit of $rel (CI runs it too):" >&2
        echo "$out" | grep -E '❌|ERROR' | head -30 >&2
        exit 2
      fi
    fi
    exit 0
    ;;
esac
exit 0

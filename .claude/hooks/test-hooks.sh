#!/bin/bash
# Tests of the Claude Code hooks of kafka-docker-playground (.claude/hooks/pre-tool-use.sh): each case is a tool call that
# must be blocked or allowed. Self-contained: a throwaway git repository (with a modified reproduction-models folder and
# a worktree) in a temporary folder. Run by .github/workflows/check-agent-docs.yml.

hooks_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
H="$hooks_dir/pre-tool-use.sh"

tmp=$(mktemp -d -t kdp-hooks-XXXXXXXXXX)
trap 'rm -rf "$tmp"' EXIT
M="$tmp/main"
W="$tmp/worktree"
git init -q "$M"
(
  cd "$M" || exit 1
  git config user.email t@t && git config user.name t
  mkdir -p reproduction-models scripts/cli docs
  echo a > reproduction-models/a
  echo x > scripts/cli/playground
  git add -A && git commit -qm init
  git worktree add -q "$W" -b test-branch
  # the submodule pointer is modified in the main checkout, as in a real clone
  echo b > reproduction-models/a
) || exit 1

pass=0
fail=0
check () { # expect(block|allow) cwd tool tool_input_json
  local expect="$1" cwd="$2" tool="$3" ti="$4"
  local out rc got
  out=$(jq -n --arg t "$tool" --arg c "$cwd" --argjson ti "$ti" '{tool_name: $t, cwd: $c, tool_input: $ti}' | "$H" 2>&1)
  rc=$?
  if [ $rc -eq 2 ]; then got=block; else got=allow; fi
  if [ "$got" == "$expect" ]
  then
    pass=$((pass + 1))
  else
    fail=$((fail + 1))
    echo "❌ expected $expect, got $got: $tool $(jq -c . <<< "$ti")"
    [ -n "$out" ] && echo "   $out"
  fi
}
b () { check "$1" "$2" Bash "$(jq -n --arg c "$3" '{command: $c}')"; }
e () { check "$1" "$M" Edit "$(jq -n --arg f "$2" '{file_path: $f}')"; }

# generated files and local state
e block "$M/scripts/cli/playground"
e block "$M/scripts/cli/completions.zsh"
e block "$M/docs/content.md"
e block "$M/docs/playground connector.md"
e block "$M/playground.ini"
e allow "$M/scripts/cli/src/commands/run.sh"
e allow "$M/docs/how-to-use.md"
e allow "$M/docs/content-template.md"
e allow "$tmp/outside.sh"

# a heredoc inside a heredoc with the same delimiter
b block "$M" $'cat > /tmp/x.sh <<EOF\nplayground connector create-or-update -c a << EOF\n{}\nEOF\nEOF'
b block "$M" $'cat > /tmp/x.sh << \'EOF\'\nplayground topic produce << \'EOF\'\nx\nEOF\nEOF'
b allow "$M" $'cat > /tmp/x.sh <<\'SCRIPT_END\'\nplayground connector create-or-update -c a << EOF\n{}\nEOF\nSCRIPT_END'
b allow "$M" $'cat > /tmp/x.json <<EOF\n{}\nEOF'
b allow "$M" $'playground connector create-or-update -c a << EOF\n{}\nEOF'

# git stash in a worktree
b block "$W" "git stash"
b block "$W" "git status && git stash pop"
b allow "$W" "git stash list"
b allow "$M" "git stash"
b allow "$W" "KDP_HOOK_ALLOW=1 git stash"

# what never goes in a commit
b block "$M" "git add reproduction-models"
b block "$W" "git add playground.ini"
b block "$W" "git add foo.pem"
b block "$M" "git add -A"
b block "$M" "git commit -am 'x'"
b allow "$M" "git add scripts/cli/src/commands/run.sh .claude/settings.json"
b allow "$W" "git add -A"
b allow "$M" "git commit -m 'fix'"

# examples, stop.sh, environments and labs executed directly
b block "$M" "bash other/deep-dive-labs/run-and-versions.sh --help"
b block "$M" "bash connect/connect-http-sink/http_no_auth.sh"
b block "$M" "./connect/connect-http-sink/stop.sh"
b block "$M" "cd $M && bash -x environment/plaintext/start.sh"
b block "$M" "PLAYGROUND_ENVIRONMENT=sasl-ssl bash connect/connect-http-sink/http_no_auth.sh"
b allow "$M" "bash -n other/deep-dive-labs/run-and-versions.sh"
b allow "$M" "bash -n connect/connect-http-sink/http_no_auth.sh && echo ok"
b allow "$M" "playground run -f connect/connect-http-sink/http_no_auth.sh"
b allow "$M" "scripts/run-tests.sh connect/connect-http-sink"
b allow "$M" "cat connect/connect-http-sink/http_no_auth.sh | head"
b allow "$M" "grep -n foo connect/connect-http-sink/http_no_auth.sh"
b allow "$M" "KDP_HOOK_ALLOW=1 bash other/deep-dive-labs/run-and-versions.sh"
b allow "$M" "bash scripts/check-agent-docs.sh"
# a variable that only holds the path of an example (then a command that reads it): not an execution
b allow "$M" "f=reproduction-models/connect-x/repro.sh; playground repro status -f \"\$PWD/\$f\" --expected a"
b allow "$M" "cd $M; m=connect/connect-http-sink/http_no_auth.sh; bash -n \$m"
b block "$M" "f=x; bash connect/connect-http-sink/http_no_auth.sh"
b block "$M" "TAG=8.0.3 ./connect/connect-http-sink/http_no_auth.sh"

if [ $fail -gt 0 ]
then
  echo "🔥 hooks: $fail failed, $pass passed"
  exit 1
fi
echo "✅ hooks: $pass cases passed"

#!/bin/bash
# Checks that the guidance written for AI agents (CLAUDE.md, .claude/skills/, docs/which-command.md, docs/claude-code.md)
# still matches the repository:
#
#   1. every `playground <command> <subcommand>…` quoted in code (inline `…` or fenced blocks) exists in the command tree
#      (scripts/cli/src/commands/*.yml, private commands and aliases included)
#   2. every skill has a SKILL.md whose frontmatter name is its folder name, and a description
#   3. every skill is listed in .claude/skills/README.md and docs/claude-code.md, and every skill they link exists
#
# Run by .github/workflows/check-agent-docs.yml and by the PostToolUse hook of Claude Code after an edit of these files.
# Needs yq (mikefarah) and jq. Exit code 1 when something is wrong, with one ❌ line per problem.

root_folder="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$root_folder" || exit 1

for tool in yq jq perl
do
  if ! command -v "$tool" > /dev/null 2>&1
  then
    echo "❌ $tool is required"
    exit 1
  fi
done

errors=0
err () {
  echo "❌ $*"
  errors=$((errors + 1))
}

tmp_dir=$(mktemp -d -t check-agent-docs-XXXXXXXXXX)
trap 'rm -rf "$tmp_dir"' EXIT

# ── all the command paths: "connector", "connector status", "broker transactions list", aliases too ────────────────────
# the ERB lines (<%= File.read(...) %>, flag lists of analyze/debug) are not YAML: dropped, only the names are needed
for f in scripts/cli/src/commands/*.yml
do
  grep -v '<%' "$f"
  echo '---'
done | yq -o=json -I=0 '.' 2> /dev/null | jq -r '
  def w(p): (.name) as $n | select($n != null) | (p + [$n]) as $np
    | ($np | join(" ")),
      ((.alias // empty) | if type == "array" then .[] else . end | (p + [.]) | join(" ")),
      ((.commands // .subcommands // [])[]? | w($np));
  w([])' | sort -u > "$tmp_dir/commands"

if [ "$(wc -l < "$tmp_dir/commands")" -lt 100 ]
then
  err "could not read the command tree from scripts/cli/src/commands/*.yml ($(wc -l < "$tmp_dir/commands" | tr -d ' ') commands found)"
  exit 1
fi
# commands that have subcommands
sed -nE 's/^(.+) [^ ]+$/\1/p' "$tmp_dir/commands" | sort -u > "$tmp_dir/parents"

files=(CLAUDE.md docs/which-command.md docs/claude-code.md)
while IFS= read -r f
do
  files+=("$f")
done < <(find .claude/skills -name '*.md' | sort)

# ── 1. quoted playground commands ─────────────────────────────────────────────────────────────────────────────────────
# "<file>:<line>\t<words after playground>", from inline code spans and fenced code blocks only (not from prose), and
# only where playground is in command position: start of the span / line, or after && || | ; $( then do, env assignments
# (VAR=x playground …) and a path (./scripts/cli/playground …) allowed in front
perl -ne '
  BEGIN { $fence = 0 }
  if (/^\s*(```|~~~)/) { $fence = !$fence; next }
  my @chunks = $fence ? ($_) : (/`([^`]+)`/g);
  for my $c (@chunks) {
    while ($c =~ /(?:^|&&|\|\|?|;|\$\(|\bthen\b|\bdo\b|\btimeout\s+\d+[smh]?)\s*(?:\$\s+|>\s+)?(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:\S*\/)?playground((?:[ \t]+[^\s`]+){1,4})/g) {
      print "$ARGV:$.\t$1\n";
    }
  }
  close ARGV if eof;
' "${files[@]}" > "$tmp_dir/quoted" || { err "could not extract the quoted commands (perl)"; exit 1; }

while IFS=$'\t' read -r location words
do
  read -r -a w <<< "$words"
  first="${w[0]//\\/}"
  # placeholders, variables, flags, prose words after "playground" in a code span (`playground.ini` has no space)
  [[ "$first" =~ ^[a-z][a-z0-9-]*(\|[a-z][a-z0-9-]*)*$ ]] || continue
  # an alternative list (`connector-plugin info|changelog`, `repro export|import`): every one must exist
  path_options=()
  IFS='|' read -r -a path_options <<< "$first"
  for start in "${path_options[@]}"
  do
    if ! grep -qxF "$start" "$tmp_dir/commands"
    then
      err "$location: playground $start: no such command"
      continue
    fi
    paths=("$start")
    i=1
    while [ $i -lt ${#w[@]} ]
    do
      next="${w[$i]//\\/}"
      next="${next%%[,.:;)\'\"]}"
      [[ "$next" =~ ^[a-z][a-z0-9-]*(\|[a-z][a-z0-9-]*)*$ ]] || break
      new_paths=()
      for p in "${paths[@]}"
      do
        grep -qxF "$p" "$tmp_dir/parents" || continue
        IFS='|' read -r -a subs <<< "$next"
        for s in "${subs[@]}"
        do
          if grep -qxF "$p $s" "$tmp_dir/commands"
          then
            new_paths+=("$p $s")
          else
            err "$location: playground $p $s: '$s' is not a subcommand of 'playground $p'"
          fi
        done
      done
      [ ${#new_paths[@]} -eq 0 ] && break
      paths=("${new_paths[@]}")
      i=$((i + 1))
    done
  done
done < "$tmp_dir/quoted"

# ── 2. skill frontmatter ──────────────────────────────────────────────────────────────────────────────────────────────
skills=()
for dir in .claude/skills/*/
do
  name=$(basename "$dir")
  skills+=("$name")
  skill_file="$dir/SKILL.md"
  if [ ! -f "$skill_file" ]
  then
    err ".claude/skills/$name: no SKILL.md"
    continue
  fi
  if [ "$(head -1 "$skill_file")" != "---" ]
  then
    err ".claude/skills/$name/SKILL.md: no frontmatter (first line must be ---)"
    continue
  fi
  frontmatter=$(awk 'NR == 1 { next } /^---$/ { exit } { print }' "$skill_file")
  fm_name=$(sed -nE 's/^name:[[:space:]]*//p' <<< "$frontmatter" | head -1)
  if [ "$fm_name" != "$name" ]
  then
    err ".claude/skills/$name/SKILL.md: frontmatter name is '$fm_name', the folder is '$name'"
  fi
  if ! grep -qE '^description:' <<< "$frontmatter"
  then
    err ".claude/skills/$name/SKILL.md: no description in the frontmatter (Claude Code picks a skill by its description)"
  fi
done

# ── 3. skill tables ───────────────────────────────────────────────────────────────────────────────────────────────────
for name in "${skills[@]}"
do
  grep -qF "($name/SKILL.md)" .claude/skills/README.md || err ".claude/skills/README.md: skill $name is missing from the table"
  grep -qF ".claude/skills/$name/SKILL.md" docs/claude-code.md || err "docs/claude-code.md: skill $name is missing from the table"
done
while IFS= read -r linked
do
  [ -d ".claude/skills/$linked" ] || err ".claude/skills/README.md: links skill $linked, which does not exist"
done < <(grep -oE '\(([a-z0-9-]+)/SKILL\.md\)' .claude/skills/README.md | sed -E 's/^\(([^/]+)\/.*/\1/' | sort -u)
while IFS= read -r linked
do
  [ -d ".claude/skills/$linked" ] || err "docs/claude-code.md: links skill $linked, which does not exist"
done < <(grep -oE '\.claude/skills/[a-z0-9-]+/SKILL\.md' docs/claude-code.md | sed -E 's|\.claude/skills/([^/]+)/.*|\1|' | sort -u)

checked=$(wc -l < "$tmp_dir/quoted" | tr -d ' ')
if [ $errors -gt 0 ]
then
  echo "🔥 $errors problem(s) in the agent docs ($checked quoted playground commands, ${#skills[@]} skills checked)"
  exit 1
fi
echo "✅ agent docs OK: $checked quoted playground commands, ${#skills[@]} skills"

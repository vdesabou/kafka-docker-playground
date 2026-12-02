#!/bin/bash
# Checks that the guidance written for AI agents (CLAUDE.md, AGENTS.md, .claude/skills/, docs/which-command.md,
# docs/claude-code.md) still matches the repository:
#
#   1. every `playground <command> <subcommand>… --flag` quoted in code (inline `…` or fenced blocks) exists in the
#      command tree (scripts/cli/src/commands/*.yml: private commands, aliases, imported and ERB-included flags), and so
#      does every command of the command family table of CLAUDE.md (written without the "playground" prefix)
#   2. every skill has a SKILL.md whose frontmatter name is its folder name, and a description
#   3. every skill is listed in .claude/skills/README.md and docs/claude-code.md, and every skill they link exists
#
# Run by .github/workflows/check-agent-docs.yml and by the PostToolUse hook of Claude Code after an edit of these files.
# Needs yq (mikefarah), jq and perl. Exit code 1 when something is wrong, with one ❌ line per problem.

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

# ── the command tree ──────────────────────────────────────────────────────────────────────────────────────────────────
# The command files as bashly sees them: the ERB includes of flag lists (<%= File.read('src/flags/x.yml').gsub(…) %>)
# and the "- import: src/<flags|commands>/….yml" items expanded (paths relative to scripts/cli/, as for bashly)
(
  cd scripts/cli || exit 1
  perl -e '
    sub slurp { local $/; open(my $f, "<", $_[0]) or return ""; my $c = <$f>; close $f; return $c }
    # the text of a file with its includes expanded, every line prefixed with $indent (imports can be nested:
    # src/commands/account.yml imports src/commands/account/<provider>.yml)
    sub expand {
      my ($path, $depth) = @_;
      return "" if $depth > 5;
      my $out = "";
      for my $l (split(/\n/, slurp($path))) {
        if ($l =~ /^<%=\s*File\.read\(\x27([^\x27]+)\x27\)\.gsub\(\/\^\(\?=\.\)\/,\s*\x27([^\x27]*)\x27\)\s*%>/) {
          my ($inc, $indent) = ($1, $2);
          my $c = expand($inc, $depth + 1);
          $c =~ s/^(?=.)/$indent/mg;
          $out .= $c;
          next;
        }
        if ($l =~ /^(\s*)- import:\s*(src\/\S+\.yml)\s*$/) {
          my ($indent, $inc) = ($1, $2);
          my @lines = grep { !/^\s*(#.*)?$/ } split(/\n/, expand($inc, $depth + 1));
          my $first = 1;
          for (@lines) { $out .= ($first ? "$indent- $_\n" : "$indent  $_\n"); $first = 0 }
          next;
        }
        next if $l =~ /<%/;
        $out .= "$l\n";
      }
      return $out;
    }
    for my $file (@ARGV) { print expand($file, 0); print "---\n" }' src/commands/*.yml
) > "$tmp_dir/commands.yml"

# P <path> (a command), A <alias path> <path>, F <path> <flag>, C <path> (catch_all: accepts any argument)
yq -o=json -I=0 '.' "$tmp_dir/commands.yml" 2> /dev/null | jq -r '
  def names: if type == "array" then .[] elif type == "string" then . else empty end;
  def w(p): (.name) as $n | select($n != null) | (p + [$n]) as $np | ($np | join(" ")) as $path
    | "P\t\($path)",
      ((.alias // empty) | names | "A\t\((p + [.]) | join(" "))\t\($path)"),
      ((.flags // [])[]? | objects | ((.long // empty), (.short // empty), (.alias // empty | names)) | "F\t\($path)\t\(.)"),
      (if (.catch_all // false) != false then "C\t\($path)" else empty end),
      ((.commands // .subcommands // [])[]? | w($np));
  w([])' > "$tmp_dir/tree"

if [ "$(grep -c '^P' "$tmp_dir/tree")" -lt 100 ]
then
  err "could not read the command tree from scripts/cli/src/commands/*.yml ($(grep -c '^P' "$tmp_dir/tree") commands found)"
  exit 1
fi

files=(CLAUDE.md docs/which-command.md docs/claude-code.md)
[ -f AGENTS.md ] && files+=(AGENTS.md)
while IFS= read -r f
do
  files+=("$f")
done < <(find .claude/skills -name '*.md' | sort)

# ── 1. quoted playground commands ─────────────────────────────────────────────────────────────────────────────────────
# "<Q|B>\t<file>:<line>\t<words>": Q = what follows playground in command position (start of an inline code span or a
# line of a fenced block, or after && || | ; $( then do timeout, env assignments and a path allowed in front), up to the
# end of that shell command; B = a code span of the command family table of CLAUDE.md (no "playground" prefix).
# Quoted strings are dropped first: their words are values, not flags
perl -ne '
  BEGIN { $fence = 0; $family = 0 }
  if (/^\s*(```|~~~)/) { $fence = !$fence; next }
  if (!$fence && $ARGV eq "CLAUDE.md") {
    if (/^\| Area \|/) { $family = 1; next }
    $family = 0 unless /^\|/;
  }
  my @chunks = $fence ? ($_) : (/`([^`]+)`/g);
  for my $c (@chunks) {
    $c =~ s/"[^"]*"/Q/g;
    $c =~ s/<[^<>]*>/PLACEHOLDER/g;
    $c =~ s/\x27[^\x27]*\x27/Q/g;
    my $found = 0;
    while ($c =~ /(?:^|&&|\|\|?|;|\$\(|\bthen\b|\bdo\b|\btimeout\s+\d+[smh]?)\s*(?:\$\s+|>\s+)?(?:[A-Za-z_][A-Za-z0-9_]*=\S*\s+)*(?:\S*\/)?playground((?:[ \t]+[^\s`]+)+)/g) {
      my $rest = $1;
      # the end of this shell command: a pipe (not the \| of an alternative in a table), ; && || # << > $(
      $rest =~ s/(?:(?<!\\)\|(?!\|)|\|\||;|&&|\s#|<<|\s>|\$\().*//s;
      print "Q\t$ARGV:$.\t$rest\n";
      $found = 1;
    }
    if (!$found && $family && /^\|/ && !/^\|\s*-/) {
      print "B\t$ARGV:$.\t$c\n";
    }
  }
  close ARGV if eof;
' "${files[@]}" > "$tmp_dir/quoted" || { err "could not extract the quoted commands (perl)"; exit 1; }

perl -e '
  my (%cmd, %parent, %flags, %catch_all);
  open(my $t, "<", $ARGV[0]) or die;
  while (<$t>) {
    chomp; my @f = split /\t/;
    if ($f[0] eq "P") { $cmd{$f[1]} = $f[1] }
    elsif ($f[0] eq "A") { $cmd{$f[1]} = $f[2] }
    elsif ($f[0] eq "F") { $flags{$f[1]}{$f[2]} = 1 }
    elsif ($f[0] eq "C") { $catch_all{$f[1]} = 1 }
  }
  for my $p (keys %cmd) { my $q = $p; $parent{$q} = 1 if $q =~ s/ [^ ]+$// }
  # global flags of bashly.yml and the built-in ones
  my %global = map { $_ => 1 } qw(--vvv -v --output-level -o --help -h --version);
  my $errors = 0;
  open(my $q, "<", $ARGV[1]) or die;
  while (<$q>) {
    chomp;
    my ($kind, $loc, $words) = split /\t/, $_, 3;
    my @w = split " ", $words;
    next unless @w;
    my $first = $w[0]; $first =~ s/\\//g;
    next unless $first =~ /^[a-z][a-z0-9-]*(\|[a-z][a-z0-9-]*)*$/;
    my @starts = split /\|/, $first;
    # the family table also holds prose words in code spans (`check` is read-only, `.properties`): a bare span counts
    # when it starts with a command, or has several words
    if ($kind eq "B") {
      next unless grep({ exists $cmd{$_} } @starts) || @w > 1;
    }
    my @paths;
    for my $s (@starts) {
      if (exists $cmd{$s}) { push @paths, $cmd{$s} }
      else { print "❌ $loc: playground $s: no such command\n"; $errors++ }
    }
    next unless @paths;
    my $i = 1;
    while ($i < @w) {
      my $next = $w[$i]; $next =~ s/\\//g; $next =~ s/[,.:;)]+$//;
      last unless $next =~ /^[a-z][a-z0-9-]*(\|[a-z][a-z0-9-]*)*$/;
      my @parents = grep { $parent{$_} } @paths;
      last unless @parents;
      my @new;
      for my $p (@parents) {
        for my $s (split /\|/, $next) {
          if (exists $cmd{"$p $s"}) { push @new, $cmd{"$p $s"} }
          else { print "❌ $loc: playground $p $s: \x27$s\x27 is not a subcommand of \x27playground $p\x27\n"; $errors++ }
        }
      }
      last unless @new;
      @paths = @new;
      $i++;
    }
    next if grep { $catch_all{$_} } @paths;
    # stopped on a command group (`account <provider> setup`, `topic|broker … --cluster`): its flags are not known
    next unless grep { !$parent{$_} } @paths;
    for my $j ($i .. $#w) {
      my $tok = $w[$j]; $tok =~ s/\\//g; $tok =~ s/[,.:;)]+$//;
      # --flag, --flag=value, -f, --a|--b (alternatives in a table)
      for my $flag (split /\|/, $tok) {
        $flag =~ s/=.*//;
        next unless $flag =~ /^(--[a-z0-9][a-z0-9-]*|-[a-zA-Z])$/;
        next if $global{$flag};
        next if grep { $flags{$_}{$flag} } @paths;
        my $where = join(" or ", map { "playground $_" } @paths);
        print "❌ $loc: $flag is not a flag of \x27$where\x27\n";
        $errors++;
      }
    }
  }
  exit($errors > 0 ? 1 : 0);
' "$tmp_dir/tree" "$tmp_dir/quoted" > "$tmp_dir/quoted-errors"
if [ -s "$tmp_dir/quoted-errors" ]
then
  cat "$tmp_dir/quoted-errors"
  errors=$((errors + $(wc -l < "$tmp_dir/quoted-errors")))
fi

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
flags_known=$(grep -c '^F' "$tmp_dir/tree")
if [ $errors -gt 0 ]
then
  echo "🔥 $errors problem(s) in the agent docs ($checked quoted commands, $flags_known flags known, ${#skills[@]} skills checked)"
  exit 1
fi
echo "✅ agent docs OK: $checked quoted commands and their flags, ${#skills[@]} skills"

#!/usr/bin/env bash
# doctor.sh: read-only health check for the fleet. Exits non-zero on any FAIL.
# Complements dotfiles-nix's ic-doctor (toolchain-wide); this one is
# manifest-driven and covers exactly the fleet contract:
#   repos present + on default branch + correct remotes (an is_fork: false own
#     repo has only origin; an upstream remote on one is a warn; a push_remote
#     entry must have that remote on the fork, and its origin may be the parent)
#   identity resolves to Shreejit Verma <shreejitverma@gmail.com> everywhere
#   no local user.email/user.name overrides
#   every provides_bin resolves on PATH, duplicate copies on PATH are flagged
#     (and npm links point at the clones)
#   no alias/binary collisions from aliases.zsh
#   repos.txt matches the manifest's sync: true forks (server-side drift)
#   server-side sync: the last completed fleet-sync run succeeded, recently
#     (bin/fleet-sync-last-run.sh; failure, timed_out, startup_failure FAIL;
#     unreachable GitHub is a warn)
#   sync LaunchAgent loaded, last sync run had no failures (warns on diverged
#     forks and, when the log has a manual:[] field, sync:false forks behind
#     upstream)
#   smoke: every CLI answers --version or --help with exit 0
#   grok: PATH grok is xAI Grok Build at ~/.local/bin/grok only (a second copy
#     is a FAIL); ~/.grok/AGENTS.md is the personal-layer GROK.md, not Claude's
#   runner-up: the installed build matches the clone and, when a setup file
#     exists, check-config passes and the coordinator agent runs
#     (bin/install-runner-up.sh --check)
#   pi-launcher: the pi-signed cask is the notarized Team 9T2J7MNUP9 build at
#     or past the fork's release (bin/install-pi-launcher.sh --check)
set -uo pipefail

GH_ROOT="$HOME/github"
FLEET_DIR="$GH_ROOT/.fleet"
MANIFEST="$FLEET_DIR/manifest.yaml"
IDENT="Shreejit Verma <shreejitverma@gmail.com>"
AGENT_LABEL="org.nix-community.home.sync-forks"

fail=0
ok()   { printf '  ok    %s\n' "$*"; }
warn() { printf '  warn  %s\n' "$*"; }
bad()  { printf '  FAIL  %s\n' "$*"; fail=1; }

[ -f "$MANIFEST" ] || { echo "FAIL: manifest missing at $MANIFEST"; exit 1; }

entries() {
  awk '
    function flush() {
      if (name != "") printf "%s|%s|%s|%s|%s|%s|%s\n", name, branch, upstream, kind, fork, push, bins
      name = ""; branch = "main"; upstream = ""; kind = ""; fork = "true"; push = "origin"; bins = ""
    }
    /^- name:/           { flush(); name = $3 }
    /^  is_fork:/        { fork = $2 }
    /^  push_remote:/    { push = $2 }
    /^  default_branch:/ { branch = $2 }
    /^  upstream:/       { upstream = $2 }
    /^  kind:/           { kind = $2 }
    /^  provides_bin:/   {
      bins = $0; sub(/^  provides_bin: *\[/, "", bins); sub(/\].*/, "", bins); gsub(/,/, " ", bins)
    }
    END { flush() }
  ' "$MANIFEST"
}

echo "== repos, remotes, identity =="
while IFS='|' read -r name branch upstream kind fork push bins; do
  d="$GH_ROOT/$name"
  if [ ! -d "$d/.git" ]; then bad "$name: not cloned at $d"; continue; fi

  head=$(git -C "$d" symbolic-ref --short HEAD 2>/dev/null || echo DETACHED)
  if [ "$head" = "$branch" ]; then ok "$name: on $branch"; else warn "$name: on $head (default $branch)"; fi

  o=$(git -C "$d" remote get-url origin 2>/dev/null || echo "")
  u=$(git -C "$d" remote get-url upstream 2>/dev/null || echo "")
  if [ "$fork" = "false" ]; then
    # The owner's own repo: sync-forks pulls it from origin, so there is no
    # parent to check, and an upstream remote would mean the manifest is wrong.
    case "$o" in
      *github.com[:/]shreejitverma/"$name"*) ok "$name: origin is the own repo" ;;
      *) bad "$name: origin is '$o'" ;;
    esac
    if [ -n "$u" ]; then
      warn "$name: own repo has an upstream remote ('$u'); is it a fork (is_fork)?"
    fi
  elif [ "$push" = "origin" ]; then
    case "$o" in
      *github.com[:/]shreejitverma/"$name"*) ok "$name: origin is the fork" ;;
      *) bad "$name: origin is '$o'" ;;
    esac
    case "$u" in
      *github.com[:/]"${upstream%%/*}"/"${upstream##*/}"*) ok "$name: upstream is $upstream" ;;
      *) bad "$name: upstream is '$u', manifest says $upstream" ;;
    esac
  else
    # push_remote names where sync-forks publishes the fork, because origin
    # may be the parent on purpose (no-mistakes opens pull requests against
    # origin). That remote must be the fork; origin may be the fork or the parent.
    pr=$(git -C "$d" remote get-url "$push" 2>/dev/null || echo "")
    case "$pr" in
      *github.com[:/]shreejitverma/"$name"*) ok "$name: $push (push remote) is the fork" ;;
      *) bad "$name: push remote '$push' is '$pr', expected the fork (run: git -C $d remote add $push https://github.com/shreejitverma/$name.git)" ;;
    esac
    case "$o" in
      *github.com[:/]shreejitverma/"$name"*) ok "$name: origin is the fork" ;;
      *github.com[:/]"${upstream%%/*}"/"${upstream##*/}"*) ok "$name: origin is the parent (pull request target; pushes go to $push)" ;;
      *) bad "$name: origin is '$o'" ;;
    esac
    case "$u" in
      *github.com[:/]"${upstream%%/*}"/"${upstream##*/}"*) ok "$name: upstream is $upstream" ;;
      *) bad "$name: upstream is '$u', manifest says $upstream" ;;
    esac
  fi

  a=$(git -C "$d" var GIT_AUTHOR_IDENT 2>/dev/null | sed 's/ [0-9][0-9]* [+-][0-9]*$//')
  c=$(git -C "$d" var GIT_COMMITTER_IDENT 2>/dev/null | sed 's/ [0-9][0-9]* [+-][0-9]*$//')
  if [ "$a" = "$IDENT" ] && [ "$c" = "$IDENT" ]; then
    ok "$name: identity resolves correctly"
  else
    bad "$name: identity author='$a' committer='$c'"
  fi
  if git -C "$d" config --local user.email >/dev/null 2>&1; then
    bad "$name: local user.email override present"
  fi
  if git -C "$d" config --local user.name >/dev/null 2>&1; then
    bad "$name: local user.name override present"
  fi
done < <(entries)

echo "== binaries on PATH =="
while IFS='|' read -r name branch upstream kind fork push bins; do
  for b in $bins; do
    p=$(command -v "$b" 2>/dev/null || echo "")
    if [ -z "$p" ]; then bad "$b: not on PATH"; continue; fi
    ok "$b -> $p"
    # More than one copy on PATH is how stale versions silently shadow fresh
    # installs (found live: ~/.local/bin/no-mistakes v1.45 over go/bin v1.49).
    dups=$(type -a "$b" 2>/dev/null | grep -c "is /")
    if [ "$dups" -gt 1 ]; then
      warn "$b: $dups copies on PATH: $(type -a "$b" | grep 'is /' | awk '{print $NF}' | tr '\n' ' ')"
    fi
    # npm-linked CLIs must link back to the clone, not a stale copy.
    nm_dir="/opt/homebrew/lib/node_modules/$name"
    if [ -f "$GH_ROOT/$name/package.json" ] && [ -e "$nm_dir" ]; then
      tgt=$(readlink "$nm_dir" 2>/dev/null || echo "not-a-link")
      case "$tgt" in
        *"/github/$name") ok "$b: npm link points at the clone" ;;
        *) bad "$b: $nm_dir -> $tgt (expected the clone)" ;;
      esac
    fi
  done
done < <(entries)

echo "== alias collisions =="
if [ -f "$FLEET_DIR/aliases.zsh" ]; then
  while IFS= read -r a; do
    # An alias name that is also a real executable is a shadowing collision.
    # nm is a known, deliberate exception (user config shadows /usr/bin/nm).
    if [ -n "$a" ] && command -v "$a" >/dev/null 2>&1; then
      if [ "$a" = "nm" ]; then warn "alias nm shadows /usr/bin/nm (deliberate)"; else
        bad "alias '$a' shadows $(command -v "$a")"
      fi
    fi
  done < <(grep -oE "^alias [A-Za-z0-9_-]+=|&& alias [A-Za-z0-9_-]+=" "$FLEET_DIR/aliases.zsh" \
           | grep -oE "[A-Za-z0-9_-]+=$" | tr -d '=')
  ok "alias collision scan complete"
else
  warn "aliases.zsh not generated yet"
fi

echo "== server-side list drift =="
if [ -f "$FLEET_DIR/repos.txt" ]; then
  # Only forks: the server-side layer runs gh repo sync, which has no parent
  # to sync an own repo (is_fork: false) from.
  want=$(awk '
    function flush() { if (name != "" && sync == "true" && fork != "false") print name }
    /^- name:/    { flush(); name = $3; sync = ""; fork = "true" }
    /^  sync:/    { sync = $2 }
    /^  is_fork:/ { fork = $2 }
    END           { flush() }
  ' "$MANIFEST")
  have=$(grep -v '^#' "$FLEET_DIR/repos.txt" | grep -v '^$')
  if [ "$want" = "$have" ]; then
    ok "repos.txt matches the manifest's sync: true forks"
  else
    bad "repos.txt drifted from the manifest - regenerate it (see README)"
  fi
else
  warn "repos.txt missing (server-side sync list)"
fi

echo "== server-side sync =="
# A fork the workflow token cannot reach fails only on GitHub; the local
# layer still syncs it, so without this nothing here would show it.
# bin/fleet-sync-last-run.sh owns the check and prints ok/warn/FAIL lines.
ss_status=0
ss_out=$("$FLEET_DIR/bin/fleet-sync-last-run.sh" </dev/null 2>&1) || ss_status=$?
printf '%s\n' "$ss_out" | sed 's/^/  /'
[ "$ss_status" -eq 0 ] || fail=1

echo "== sync agent =="
if launchctl print "gui/$(id -u)/$AGENT_LABEL" >/dev/null 2>&1; then
  ok "LaunchAgent $AGENT_LABEL loaded"
else
  bad "LaunchAgent $AGENT_LABEL not loaded"
fi
# sync-forks names each log sync-YYYYMMDD.log, so the glob's last match (the
# glob sorts by name) is the newest run.
last_log=""
for f in "$FLEET_DIR"/logs/sync-*.log; do [ -e "$f" ] && last_log=$f; done
if [ -n "$last_log" ]; then
  done_line=$(grep "===== done" "$last_log" | tail -1)
  if [ -z "$done_line" ]; then
    warn "last sync log has no completion line ($last_log)"
  elif grep -q "failed:\[ \]" <<<"$done_line"; then
    ok "last sync run clean: $(basename "$last_log")"
    grep -q "diverged:\[ \]" <<<"$done_line" || warn "diverged forks present: see $last_log"
    if grep -q "manual:\[" <<<"$done_line"; then
      grep -q "manual:\[ \]" <<<"$done_line" \
        || warn "sync:false forks are behind upstream: see $last_log"
    fi
  else
    bad "last sync run had failures: $done_line"
  fi
else
  warn "no fleet sync log yet (agent runs daily at 10:00 or on load)"
fi

echo "== grok (xAI Grok Build) =="
# Grok is a vendor-installed CLI, not a fleet fork. Confirm PATH grok is xAI
# Grok Build at ~/.local/bin/grok only (a second copy, typically npm's
# @xai-official/grok, is a FAIL), and that ~/.grok/AGENTS.md is the separate
# personal-layer file rather than Claude's.
if p=$(command -v grok 2>/dev/null); then
  if v=$(grok --version </dev/null 2>/dev/null | head -1); then
    case "$v" in
      grok\ *\[stable\]|grok\ *\[beta\]|grok\ *\[nightly\]) ok "grok $v ($p)" ;;
      *) bad "grok at $p is not xAI Grok Build (got: $v). Install with: curl -fsSL https://x.ai/cli/install.sh | bash" ;;
    esac
  else
    bad "grok at $p does not answer --version"
  fi
  if [ "$p" != "$HOME/.local/bin/grok" ]; then
    bad "grok on PATH is $p, want ~/.local/bin/grok (official installer; npm uninstall -g @xai-official/grok)"
  fi
  grok_paths=$(type -a grok 2>/dev/null | awk '/is \// { if (!seen[$NF]++) print $NF }')
  dups=$(printf '%s\n' "$grok_paths" | grep -c '^/' || true)
  if [ "$dups" -gt 1 ]; then
    bad "grok: $dups copies on PATH: $(printf '%s\n' "$grok_paths" | tr '\n' ' ')(keep ~/.local/bin/grok; npm uninstall -g @xai-official/grok)"
  fi
  if [ -d "$HOME/.grok" ]; then
    case "$(readlink "$HOME/.grok/AGENTS.md" 2>/dev/null)" in
      "$GH_ROOT"/agents/GROK.md) ok "grok AGENTS.md is the separate personal-layer file" ;;
      "$HOME"/AGENTS.md|"$HOME"/.claude/CLAUDE.md) bad "grok AGENTS.md still points at Claude's file (run: ic-link)" ;;
      *) warn "grok AGENTS.md is not the versioned ~/github/agents/GROK.md (run: ic-link)" ;;
    esac
  else
    warn "grok binary present but ~/.grok missing"
  fi
else
  warn "grok not on PATH (install: curl -fsSL https://x.ai/cli/install.sh | bash)"
fi

echo "== pi-launcher (signed identity) =="
# The installed app, not the clone, is the product: a stale or re-signed
# cask would silently hand firstmate's pi-signed harness the wrong identity.
# bin/install-pi-launcher.sh owns every check and prints ok/warn/FAIL lines.
if grep -q '^- name: pi-launcher$' "$MANIFEST"; then
  pil_status=0
  pil_out=$("$FLEET_DIR/bin/install-pi-launcher.sh" --check </dev/null 2>&1) || pil_status=$?
  printf '%s\n' "$pil_out" | sed 's/^/  /'
  [ "$pil_status" -eq 0 ] || fail=1
fi

echo "== runner-up (coordinator) =="
# A setup file means jobs are routed here, so a coordinator that is not
# running, or a setup check-config refuses, leaves CI queued at GitHub.
# bin/install-runner-up.sh owns every check and prints ok/warn/FAIL lines.
if grep -q '^- name: runner-up$' "$MANIFEST"; then
  ru_status=0
  ru_out=$("$FLEET_DIR/bin/install-runner-up.sh" --check </dev/null 2>&1) || ru_status=$?
  printf '%s\n' "$ru_out" | sed 's/^/  /'
  [ "$ru_status" -eq 0 ] || fail=1
fi

echo "== smoke =="
if command -v timeout >/dev/null 2>&1; then
  run_limited() { timeout 10 "$@"; }
else
  warn "timeout not on PATH (brew install coreutils); smoke tests run without a 10s limit"
  run_limited() { "$@"; }
fi
while IFS='|' read -r name branch upstream kind fork push bins; do
  # Only kind: cli binaries answer --version/--help. Running arbitrary
  # utility scripts (dotfiles' up, sync-forks, note, ...) with junk args
  # EXECUTES them - never smoke-test anything but real CLIs.
  [ "$kind" = "cli" ] || continue
  for b in $bins; do
    command -v "$b" >/dev/null 2>&1 || continue
    # </dev/null: never let a CLI wait on (or slurp) the loop's manifest pipe;
    # timeout: a hanging tool is a FAIL, not a stuck doctor.
    if run_limited "$b" --version </dev/null >/dev/null 2>&1 \
       || run_limited "$b" --help </dev/null >/dev/null 2>&1; then
      ok "$b answers --version/--help"
    else
      bad "$b: neither --version nor --help exits 0 within 10s"
    fi
  done
done < <(entries)

echo
if [ "$fail" -eq 0 ]; then echo "DOCTOR: all checks passed"; else echo "DOCTOR: FAILURES above"; fi
exit "$fail"

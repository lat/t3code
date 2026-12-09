#!/usr/bin/env bash
# Update this fork's frontend to match the installed T3 Code (Nightly): merge the release tag for
# the installed version, install dependencies, typecheck, build apps/web, push.
# scripts/t3update-auto.sh runs it in the background after each app update.
# The Nightly loads apps/web/dist as a custom frontend (docs/user/custom-frontends.md) and reloads
# when the build lands, so nothing gets installed. Run `scripts/update-fork.sh --help` for options.

# Everything sits in one { } block so bash reads the whole file before running any of it.
# Otherwise a merge that rewrites this file mid-run could break the run.
{
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
BRANCH="ui/home-dashboard"
APP_NAME="T3 Code (Nightly)"
APP_PATH="/Applications/$APP_NAME.app"
OLD_APP_NAME="T3 Code (Beta)"
DIST="$REPO/apps/web/dist"
# The upstream commit that added View → Use Custom Frontend (#51214). Older apps can't load the fork.
CUSTOM_FRONTEND_COMMIT="7198bdf27e"
# Files the old DMG build regenerated. Local changes to them are thrown away before merging.
GENERATED_FILES=("apps/desktop/src/preview/AnnotationStyles.generated.ts")
SELF="$REPO/scripts/update-fork.sh"
T3_CLI="$HOME/.t3/bin/t3"
# When the merge, typecheck or build fail, a thread in this T3 project asks an agent to fix it.
AGENT_PROJECT="$HOME/.t3"
# Logs of failed steps. Inside .git so they're never committed.
LOG_DIR="$REPO/.git/t3update"

export PATH="$HOME/.local/share/vite-plus/bin:$PATH"

# ---------- helpers ----------

if [ -t 1 ]; then
  B=$'\e[1m' DIM=$'\e[2m' RED=$'\e[31m' GRN=$'\e[32m' YLW=$'\e[33m' CYN=$'\e[36m' R=$'\e[0m'
else
  B="" DIM="" RED="" GRN="" YLW="" CYN="" R=""
fi

step() { printf '\n%s==> %s%s\n' "$B$CYN" "$*" "$R"; }
info() { printf '    %s\n' "$*"; }
ok()   { printf '    %s✓ %s%s\n' "$GRN" "$*" "$R"; }
warn() { printf '    %s! %s%s\n' "$YLW" "$*" "$R"; }
die()  { printf '\n%s✗ %s%s\n' "$RED$B" "$*" "$R" >&2; exit 1; }

# Captures ps first so the matcher's own command line can't match itself.
app_running() {
  local procs
  procs="$(ps -axo command=)"
  grep -qF "/$1.app/Contents/MacOS/" <<<"$procs"
}

# Prints the log file $1 without color codes.
plain_log() { sed $'s/\x1b\\[[0-9;?]*[A-Za-z]//g' "$1"; }

# Creates an empty log file for step $1 and prints its path. Only the 10 newest logs are kept.
new_log() {
  local f
  mkdir -p "$LOG_DIR"
  f="$LOG_DIR/$(date +%F-%H%M%S)-$1.log"
  : >"$f"
  ls -1t "$LOG_DIR"/*.log 2>/dev/null | tail -n +11 | while read -r old; do rm -f "$old"; done
  printf '%s' "$f"
}

# The part of log $1 an agent needs first: its error lines, then its last lines.
log_excerpt() {
  local text errors
  text="$(plain_log "$1")"
  errors="$(grep -E 'error TS[0-9]+|(^| )FAIL |✗|×|ERR_|Error: ' <<<"$text" | grep -v 'TaggedError' | head -n 40 || true)"
  [ -n "$errors" ] && printf 'Error lines:\n```\n%s\n```\n\n' "$errors"
  printf 'Last 40 lines:\n```\n%s\n```\n' "$(tail -n 40 <<<"$text")"
}

# Opens a thread in T3 that asks an agent to fix a failed step, so you only have to rerun the script.
#   hand_to_agent <title> <what happened> <what to do> <command to rerun> [log file]
# Skipped with --no-agent. It won't open a second thread for the same failure on the same commits.
# If T3 can't be reached, the prompt goes to the clipboard instead.
hand_to_agent() {
  local title="$1" what="$2" todo="$3" rerun="$4" log="${5:-}" key prompt out file
  local history="" logpart=""
  [ "$AGENT" = 1 ] || return 0

  mkdir -p "$LOG_DIR"
  key="$title $(git rev-parse HEAD) $TAG"
  if [ -f "$LOG_DIR/last-thread" ] && [ "$(sed -n 1p "$LOG_DIR/last-thread")" = "$key" ]; then
    info "A T3 thread for this failure is already open (thread $(sed -n 2p "$LOG_DIR/last-thread"))."
    info "When it's done, run: ${B}$rerun${R}"
    return 0
  fi

  [ -n "${PRE_MERGE:-}" ] \
    && history="Before this run merged $TAG, $BRANCH was at ${PRE_MERGE:0:10}; \`git reset --hard ${PRE_MERGE:0:10}\` undoes the merge if it comes to that."
  [ -n "$log" ] && logpart="Full log: $log"$'\n\n'"$(log_excerpt "$log")"

  read -r -d '' prompt <<EOF || true
\`t3update\` ($SELF) stopped: $what

The repo is $REPO, on branch $BRANCH: my fork of pingdotgg/t3code. Only its web frontend is used: the installed $APP_NAME ($APP_VERSION) loads $DIST as a custom frontend (docs/user/custom-frontends.md), so the fork is kept on the release tag for that version, $TAG. FORK.md explains the fork. Its own changes are in \`git log $TAG..$BRANCH\`; the main one is the new-thread home dashboard (search for showHomeDashboard and data-home-hero). $history

What to do: $todo

- Keep upstream's behavior and re-apply the fork's changes on top of it.
- Check the fix with the narrowest checks that cover it, such as \`vp run typecheck\` or the affected test files. vp is in ~/.local/share/vite-plus/bin.
- If something also fails on unmodified $TAG, don't fix it; tell me instead.
- Don't push and don't run t3update.
- When you're done, tell me to run \`$rerun\`.

$logpart
EOF

  step "Handing this to an agent in T3"
  if [ -x "$T3_CLI" ] && out="$("$T3_CLI" thread start --title "$title" "$AGENT_PROJECT" - <<<"$prompt" 2>&1)"; then
    printf '%s\n%s\n' "$key" "$(tail -n 1 <<<"$out")" >"$LOG_DIR/last-thread"
    ok "Opened \"$title\" in T3, in the ~/.t3 project"
    info "When the agent is done, run: ${B}$rerun${R}"
  else
    [ -n "${out:-}" ] && printf '%s\n' "$out" | sed 's/^/      /'
    file="$LOG_DIR/agent-prompt.md"
    printf '%s\n' "$prompt" >"$file"
    pbcopy <"$file" 2>/dev/null || true
    warn "Couldn't reach T3, so no thread was opened. The prompt for an agent is on your clipboard"
    info "and in $file"
  fi
}

# Exit code for "not now": the auto job (scripts/t3update-auto.sh) retries later without a fuss.
SKIPPED=3
# In --auto mode, stop quietly and let the next run retry; otherwise stop with an error.
skip_or_die() {
  if [ "$AUTO" = 1 ]; then
    printf '%s- skipped: %s%s\n' "$DIM" "$*" "$R"
    exit "$SKIPPED"
  fi
  die "$*"
}

# True while you might be looking at T3: it's the app in front and you've touched the keyboard or
# mouse in the last 2 minutes. Reloading while it's in the background or you're away goes unnoticed.
t3_in_use() {
  local front idle
  front="$(lsappinfo info -only name "$(lsappinfo front)" 2>/dev/null || true)"
  grep -q 'T3 Code' <<<"$front" || return 1
  idle="$(ioreg -c IOHIDSystem | awk '/HIDIdleTime/ {print int($NF / 1000000000); exit}')"
  [ "${idle:-0}" -lt 120 ]
}

# Runs a command with its output logged. On failure, hands the log to an agent and exits.
#   run_logged <log name> <title> <what happened> <what to do> -- command...
run_logged() {
  local name="$1" title="$2" what="$3" todo="$4" log
  shift 5
  log="$(new_log "$name")"
  if ! FORCE_COLOR=1 "$@" 2>&1 | tee "$log"; then
    warn "That failed. The log is in $log"
    [ -n "${PRE_MERGE:-}" ] && info "To undo the merge: git reset --hard ${PRE_MERGE:0:10}"
    hand_to_agent "$title" "$what" "$todo" "t3update --rebuild" "$log"
    exit 1
  fi
  rm -f "$log"
}

usage() {
  cat <<EOF
${B}t3update${R} (scripts/update-fork.sh): bring your T3 Code fork ($BRANCH) up to the
version of the installed $APP_NAME and rebuild its frontend in apps/web/dist.

  1. Reads the version from About T3 Code and merges its release tag (v<version>).
  2. Installs dependencies and runs the typecheck.
  3. Builds apps/web. The open T3 window reloads by itself when the build lands.
  4. Pushes $BRANCH to your GitHub fork.

Options:
  --version <v>   use this version instead of the installed app's (e.g. 0.1.16-nightly.20261209.5954)
  --rebuild       typecheck and build even when there's nothing new to merge
  --skip-checks   don't run the typecheck
  --no-push       don't push to your GitHub fork
  --no-agent      when the merge, typecheck or build fail, don't open a T3 thread to fix them
  --when-idle     build in the background, but swap the new build in (which reloads the T3
                  window) only while T3 isn't in front or you've been away for 2 minutes
  --auto          used by the background job: implies --when-idle, and stops quietly (exit 3)
                  instead of switching branches or touching a checkout you're working in
  -h, --help      show this help

It's safe to run inside T3: nothing quits or reinstalls the app. The new build goes to a staging
folder first and replaces apps/web/dist in one step, so the window reloads once.
The background job that runs this after app updates: scripts/t3update-auto.sh --help
EOF
}

# ---------- args ----------

REBUILD=0 SKIP_CHECKS=0 PUSH=1 AGENT=1 WHEN_IDLE=0 AUTO=0 APP_VERSION="" TAG="" PRE_MERGE=""
while [ $# -gt 0 ]; do
  case "$1" in
    --version) [ $# -ge 2 ] || die "--version needs a value."; APP_VERSION="${2#v}"; shift ;;
    --version=*) APP_VERSION="${1#--version=}"; APP_VERSION="${APP_VERSION#v}" ;;
    --rebuild) REBUILD=1 ;;
    --skip-checks) SKIP_CHECKS=1 ;;
    --no-push) PUSH=0 ;;
    --no-agent) AGENT=0 ;;
    --when-idle) WHEN_IDLE=1 ;;
    --auto) AUTO=1 WHEN_IDLE=1 ;;
    -h|--help) usage; exit 0 ;;
    install|--build-only|--dev|--skip-dev|-y|--yes)
      die "'$1' belonged to the old DMG flow. t3update no longer builds or installs the app; see FORK.md." ;;
    *) usage; die "Unknown option: $1" ;;
  esac
  shift
done

cd "$REPO"
for cmd in git gh vp; do
  command -v "$cmd" >/dev/null 2>&1 || die "'$cmd' isn't installed or isn't on PATH."
done

push_fork() {
  [ "$PUSH" = 1 ] || return 0
  [ -n "$(git rev-list "origin/$BRANCH..$BRANCH" 2>/dev/null)" ] || return 0
  step "Pushing $BRANCH to your GitHub fork"
  local out
  if out="$(git -c credential.helper= -c credential.helper='!gh auth git-credential' push origin "$BRANCH" 2>&1)"; then
    ok "Pushed"
  else
    printf '%s\n' "$out" | sed 's/^/      /'
    if grep -q 'workflow' <<<"$out"; then
      warn "Your gh login needs the 'workflow' scope. Run this once, then push again:"
      info "gh auth refresh -h github.com -s workflow"
    fi
    warn "Push failed. Your frontend is built; push later with: git push origin $BRANCH"
  fi
}

# One run at a time, whether you started it or the background job did.
LOCK="$LOG_DIR/lock"
mkdir -p "$LOG_DIR"
if ! mkdir "$LOCK" 2>/dev/null; then
  holder="$(cat "$LOCK/pid" 2>/dev/null || true)"
  if [ -n "$holder" ] && kill -0 "$holder" 2>/dev/null; then
    skip_or_die "t3update is already running (process $holder)."
  fi
  rm -rf "$LOCK"
  mkdir "$LOCK"
fi
echo $$ >"$LOCK/pid"
trap 'rm -rf "$LOCK"' EXIT

# ---------- which version ----------

step "Finding the installed version"
if [ -z "$APP_VERSION" ]; then
  [ -d "$APP_PATH" ] || die "$APP_NAME isn't installed. Get it from https://github.com/pingdotgg/t3code/releases (see FORK.md)."
  APP_VERSION="$(defaults read "$APP_PATH/Contents/Info" CFBundleShortVersionString 2>/dev/null || true)"
  [ -n "$APP_VERSION" ] || die "Couldn't read the version of $APP_PATH. Pass it with --version."
fi
TAG="v$APP_VERSION"
ok "$APP_NAME $APP_VERSION → tag $TAG"
if app_running "$OLD_APP_NAME"; then
  warn "$OLD_APP_NAME is running. Quit it: it shares ~/.t3 with $APP_NAME and must never run alongside it."
fi

# ---------- repository ----------

step "Checking the repository"

# Pick up where a conflicted merge left off.
if git rev-parse -q --verify MERGE_HEAD >/dev/null; then
  if [ -n "$(git diff --name-only --diff-filter=U)" ]; then
    warn "A merge is still in progress with unresolved conflicts:"
    git diff --name-only --diff-filter=U | sed 's/^/      /'
    die "Resolve them (or run 'git merge --abort'), then run this script again."
  fi
  [ "$AUTO" = 1 ] && skip_or_die "a merge is waiting to be finished; run t3update yourself."
  info "Finishing the merge you resolved…"
  git commit --no-edit -q
  ok "Merge committed"
  # Up to date with the tag now, but this merge hasn't been checked or built yet.
  REBUILD=1
fi

for f in "${GENERATED_FILES[@]}"; do
  if [ -n "$(git status --porcelain -- "$f")" ]; then
    git restore --staged --worktree -- "$f"
    info "${DIM}Discarded a stale build output: $f${R}"
  fi
done

if [ -n "$(git status --porcelain --untracked-files=no)" ]; then
  git status --short --untracked-files=no | sed 's/^/      /'
  skip_or_die "You have uncommitted changes. Commit or stash them first."
fi

current="$(git branch --show-current)"
if [ "$current" != "$BRANCH" ]; then
  [ "$AUTO" = 1 ] && skip_or_die "you're on '$current', not $BRANCH."
  info "Switching from '$current' to '$BRANCH'"
  git switch -q "$BRANCH"
fi
ok "On $BRANCH, working tree clean"

step "Fetching official releases"
git fetch -q upstream --tags || skip_or_die "Couldn't fetch from GitHub."
git rev-parse -q --verify "refs/tags/$TAG" >/dev/null \
  || die "There's no tag $TAG upstream. This app may be a local or preview build; pass a real release with --version."
ok "Found $TAG"

if ! git merge-base --is-ancestor "$CUSTOM_FRONTEND_COMMIT" "$TAG" 2>/dev/null; then
  die "$APP_NAME $APP_VERSION is too old to load a custom frontend. Let it update itself (or install the newest Nightly), then run this again."
fi

# Upstream commits already in the fork that the installed app doesn't have yet. A frontend ahead of
# the app can call features the app lacks; it usually clears up when the app next updates.
ahead="$(git rev-list --count "$(git merge-base HEAD upstream/main)" "^$TAG")"
if [ "$ahead" -gt 0 ]; then
  warn "The fork already has $ahead upstream commits newer than $TAG. If something breaks, update the app."
fi

behind="$(git rev-list --count "HEAD..$TAG")"
if [ "$behind" = 0 ]; then
  ok "Already includes $TAG"
  if [ "$REBUILD" = 0 ] && [ -f "$DIST/index.html" ]; then
    push_fork
    printf '\n%s✓ Nothing to update.%s Run %st3update --rebuild%s to build anyway.\n' "$GRN$B" "$R" "$B" "$R"
    exit 0
  fi
else
  info "$behind new upstream commits. Latest:"
  git log --format="      ${DIM}%h${R} %s" -n 12 "HEAD..$TAG"
  [ "$behind" -gt 12 ] && info "${DIM}…and $((behind - 12)) more${R}"

  step "Merging $TAG into $BRANCH"
  PRE_MERGE="$(git rev-parse HEAD)"
  if ! merge_out="$(git merge --no-edit -q "$TAG" 2>&1)"; then
    conflicts="$(git diff --name-only --diff-filter=U)"
    if [ -n "$conflicts" ]; then
      warn "The merge has conflicts in:"
      printf '%s\n' "$conflicts" | sed 's/^/      /'
      cat <<EOF

    Keep the official changes and re-apply the dashboard lines
    (search for ${B}showHomeDashboard${R} and ${B}data-home-hero${R}).
    Then ${B}git add${R} the files and run this script again; it finishes the merge.
    Or give up for now with: ${B}git merge --abort${R}
EOF
      hand_to_agent "Resolve t3update merge conflicts" \
        "merging $TAG into $BRANCH left conflicts in: $(printf '%s' "$conflicts" | paste -sd, - | sed 's/,/, /g')." \
        "Resolve every conflict and \`git add\` each file. Leave the merge uncommitted: t3update commits it when I run it again." \
        "t3update"
    else
      printf '%s\n' "$merge_out" | sed 's/^/      /'
      warn "The merge failed without leaving conflicts to resolve."
      hand_to_agent "Fix failed t3update merge" \
        "\`git merge --no-edit $TAG\` failed without leaving conflicts. Its output: $merge_out" \
        "Find out why and get the merge through. If it says \"could not fetch from promisor remote\", this is a partial clone (blob:none) missing an upstream file: restore any files the failed merge deleted from HEAD, fetch the missing objects, and retry. Run the merge as \`git merge --no-commit --no-ff $TAG\` and leave it uncommitted (with any conflicts resolved and added): t3update commits it when I run it again." \
        "t3update"
    fi
    exit 1
  fi
  ok "Merged (undo with: git reset --hard ${PRE_MERGE:0:10})"
fi

# ---------- install, check, build ----------

step "Installing dependencies"
run_logged deps "Fix t3update dependency install" \
  "\`vp i\` (installing dependencies) failed." \
  "Fix the cause and commit the fix on $BRANCH." \
  -- vp i
ok "Dependencies installed"

if [ "$SKIP_CHECKS" = 0 ]; then
  step "Typechecking"
  run_logged typecheck "Fix t3update typecheck errors" \
    "\`vp run typecheck\` failed after merging $TAG." \
    "Fix the type errors and commit the fix on $BRANCH." \
    -- vp run typecheck
  ok "Typecheck passed"
fi

step "Building the frontend (apps/web)"
# Build into a staging folder, then swap it in whole: building straight into dist would empty the
# folder T3 is showing and reload the window partway through.
NEXT="$LOG_DIR/dist-next" PREV="$LOG_DIR/dist-prev"
mkdir -p "$LOG_DIR"
rm -rf "$NEXT" "$PREV"
run_logged build "Fix t3update frontend build" \
  "building the frontend (\`vp build\` in apps/web) failed." \
  "Fix the cause and commit the fix on $BRANCH." \
  -- sh -c 'cd apps/web && exec vp build --outDir "$1" --emptyOutDir' sh "$NEXT"
[ -f "$NEXT/index.html" ] || die "The build finished but $NEXT/index.html is missing."
ok "Built"

if [ "$WHEN_IDLE" = 1 ] && t3_in_use; then
  info "Waiting to reload T3 until it's in the background or you've been away for 2 minutes…"
  while t3_in_use; do sleep 15; done
fi
[ -d "$DIST" ] && mv "$DIST" "$PREV"
mv "$NEXT" "$DIST"
rm -rf "$PREV"
ok "Swapped the new build into $DIST"

push_fork

printf '\n%s✓ Done.%s Your fork is on %s and the T3 window reloads with the new build.\n' "$GRN$B" "$R" "$TAG"
info "If it doesn't, choose View → Use Custom Frontend… and pick $DIST."
info "If the new build is broken, View → Restore Bundled Frontend switches back."
exit 0
}

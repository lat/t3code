#!/usr/bin/env bash
# Background job that runs t3update (scripts/update-fork.sh) after T3 Code (Nightly) updates itself.
#
#   scripts/t3update-auto.sh install     set up the macOS background job (a launchd agent)
#   scripts/t3update-auto.sh uninstall   remove it
#   scripts/t3update-auto.sh status      show whether it's on and what it last did
#   scripts/t3update-auto.sh run         what the job runs: update if the app's version changed
#
# The job wakes when the app's Info.plist changes, and once an hour in case that was missed.
# It runs at background priority and t3update --auto only reloads the T3 window while T3 isn't in
# front or you've been away for 2 minutes. It never switches branches or touches a checkout with
# uncommitted changes; it waits and tries again an hour later.

# Everything sits in one { } block so bash reads the whole file before running any of it.
{
set -euo pipefail

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SELF="$REPO/scripts/t3update-auto.sh"
UPDATE="$REPO/scripts/update-fork.sh"
LABEL="local.t3update.auto"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
APP_PATH="/Applications/T3 Code (Nightly).app"
APP_INFO="$APP_PATH/Contents/Info.plist"
STATE="$REPO/.git/t3update"
DONE_FILE="$STATE/auto-done-version"   # the app version t3update last finished for
FAILED_FILE="$STATE/auto-failed"       # "<version> <commit>": don't retry until either changes
NOTED_FILE="$STATE/auto-noted"         # the last "waiting" notice, so it's shown once
LOG="$STATE/auto.log"
SKIPPED=3                              # update-fork.sh's exit code for "not now"

app_version() { defaults read "$APP_PATH/Contents/Info" CFBundleShortVersionString 2>/dev/null || true; }
read_file() { cat "$1" 2>/dev/null || true; }

notify() {
  osascript -e 'on run argv' -e 'display notification (item 2 of argv) with title (item 1 of argv)' \
    -e 'end run' "$1" "$2" >/dev/null 2>&1 || true
}

run() {
  local version head rc reason
  mkdir -p "$STATE"
  version="$(app_version)"
  [ -n "$version" ] || exit 0
  [ "$version" = "$(read_file "$DONE_FILE")" ] && exit 0
  head="$(git -C "$REPO" rev-parse HEAD 2>/dev/null || true)"
  # Failed for this version on this commit before: an agent thread is on it. Its fix commit
  # changes HEAD, and the next hourly run tries again.
  [ "$version $head" = "$(read_file "$FAILED_FILE")" ] && exit 0

  # The updater may still be swapping the app in. Wait until it has sat still for a minute.
  while [ $(($(date +%s) - $(stat -f %c "$APP_INFO" 2>/dev/null || echo 0))) -lt 60 ]; do sleep 15; done
  version="$(app_version)"

  # Keep the log small.
  [ -f "$LOG" ] && [ "$(stat -f %z "$LOG")" -gt 2000000 ] && tail -n 2000 "$LOG" >"$LOG.tmp" && mv "$LOG.tmp" "$LOG"
  printf '\n===== %s  app %s =====\n' "$(date '+%F %T')" "$version" >>"$LOG"

  rc=0
  "$UPDATE" --auto >>"$LOG" 2>&1 || rc=$?

  case "$rc" in
    0)
      echo "$version" >"$DONE_FILE"
      rm -f "$FAILED_FILE"
      notify "T3 dashboard updated" "Your fork now matches T3 Code $version."
      ;;
    "$SKIPPED")
      reason="$(grep -E -- '- skipped: ' "$LOG" | tail -n 1 | sed 's/.*- skipped: //')"
      if [ "$version $reason" != "$(read_file "$NOTED_FILE")" ]; then
        echo "$version $reason" >"$NOTED_FILE"
        notify "T3 dashboard update waiting" "${reason:-Not now.} It tries again every hour, or run t3update."
      fi
      ;;
    *)
      echo "$version $(git -C "$REPO" rev-parse HEAD 2>/dev/null || true)" >"$FAILED_FILE"
      notify "T3 dashboard update failed" "A thread in T3 asks an agent to fix it. Log: .git/t3update/auto.log"
      ;;
  esac
}

install() {
  local version tag
  mkdir -p "$STATE" "$(dirname "$PLIST")"
  chmod +x "$SELF" "$UPDATE"
  cat >"$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$SELF</string>
    <string>run</string>
  </array>
  <key>WatchPaths</key>
  <array><string>$APP_INFO</string></array>
  <key>StartInterval</key><integer>3600</integer>
  <key>ProcessType</key><string>Background</string>
  <key>LowPriorityIO</key><true/>
  <key>Nice</key><integer>10</integer>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$HOME/.local/share/vite-plus/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>StandardOutPath</key><string>$STATE/auto-launchd.log</string>
  <key>StandardErrorPath</key><string>$STATE/auto-launchd.log</string>
</dict>
</plist>
EOF
  plutil -lint -s "$PLIST"

  # If the fork already matches the installed app, there's nothing to do until the next update.
  version="$(app_version)"
  tag="v$version"
  if [ -n "$version" ] && [ -f "$REPO/apps/web/dist/index.html" ] \
    && git -C "$REPO" merge-base --is-ancestor "$tag" HEAD 2>/dev/null; then
    echo "$version" >"$DONE_FILE"
  fi

  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$PLIST"
  echo "✓ Background job on. It runs t3update after each T3 Code (Nightly) update."
  status
}

uninstall() {
  launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
  rm -f "$PLIST"
  echo "✓ Background job removed. Run t3update yourself after app updates."
}

status() {
  if launchctl print "gui/$(id -u)/$LABEL" >/dev/null 2>&1; then
    echo "Background job: on ($PLIST)"
  else
    echo "Background job: off. Turn it on with: $SELF install"
  fi
  echo "Installed app:  $(app_version)"
  echo "Fork matches:   $(read_file "$DONE_FILE")"
  [ -f "$FAILED_FILE" ] && echo "Last failure:   $(read_file "$FAILED_FILE") (retries once that commit changes)"
  [ -f "$LOG" ] && { echo "Last run (from $LOG):"; tail -n 8 "$LOG" | sed 's/^/  /'; }
  return 0
}

case "${1:-}" in
  run) run ;;
  install) install ;;
  uninstall) uninstall ;;
  status) status ;;
  *) sed -n '2,12p' "$SELF" | sed 's/^# \{0,1\}//'; exit 1 ;;
esac
exit 0
}

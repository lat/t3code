# Updating this fork

This fork is official T3 Code (`pingdotgg/t3code`) plus the new thread dashboard, on the
`ui/home-dashboard` branch. Only its web frontend is used: the official **T3 Code (Nightly)**
app updates itself and loads this fork's build folder, `apps/web/dist`, as a custom frontend
(see `docs/user/custom-frontends.md`). Nothing gets built into an app or reinstalled.

Your chats, settings, themes, keybindings and project scripts live in `~/.t3/userdata`, outside
this repository, so rebuilding the frontend never touches them.

## Updating: `t3update`

1. **The app updates itself.** Restart T3 when it asks.
2. **Run `t3update`** in any terminal, including one inside T3.

`t3update` is an alias in `~/.zshrc` for `~/Code/t3code/scripts/update-fork.sh`. It:

1. Reads the installed Nightly's version and merges its release tag (`v<version>`), not
   `upstream/main`, so the frontend never expects features the app doesn't have yet.
2. Installs dependencies (`vp i`) and runs the typecheck (`vp run typecheck`).
3. Builds `apps/web`. The open T3 window reloads by itself when the new `index.html` lands.
4. Pushes `ui/home-dashboard` to your GitHub fork.

If the fork already has the tag, it stops early; `t3update --rebuild` builds anyway.
`t3update --help` lists the options, such as `--skip-checks`, `--no-push` and `--version <v>`.
The script lives on `ui/home-dashboard`, so run it with that branch checked out.

When the merge conflicts or fails, or dependencies, the typecheck or the build fail, it opens a
thread in T3 (in the `~/.t3` project) asking an agent to fix it, with the error lines and the path
to the full log (kept in `.git/t3update/`). When the agent is done, run the command it gives you:
`t3update` after a merge, `t3update --rebuild` after anything else. A rerun that hits the same
failure on the same commits doesn't open a second thread. If T3 isn't running, the prompt goes to
your clipboard instead. Pass `--no-agent` to turn this off.

### Automatically, in the background

`scripts/t3update-auto.sh install` sets up a macOS background job (launchd agent
`local.t3update.auto`) that runs `t3update --auto` whenever the Nightly's version changes. It
wakes when the app's `Info.plist` changes, and once an hour in case that was missed.

It stays out of your way:

- It runs at background priority (low CPU and disk priority), so the build doesn't slow you down.
- The new build goes to a staging folder (`.git/t3update/dist-next`) and replaces
  `apps/web/dist` in one step, so the window reloads once, not partway through the build. It waits
  to swap until T3 isn't the app in front or you haven't touched the keyboard or mouse for 2
  minutes. Unsent drafts survive the reload, and running agents keep working.
- It never switches branches, finishes a merge or touches a checkout with uncommitted changes. It
  waits, shows one notification saying why, and tries again an hour later.
- When it finishes it shows a notification. When it fails it shows a notification, and the usual
  fix thread opens in T3. Once the agent commits a fix, the next hourly run tries again.

`scripts/t3update-auto.sh status` shows whether it's on and what it last did (full log in
`.git/t3update/auto.log`); `scripts/t3update-auto.sh uninstall` removes it. Running `t3update`
yourself still works; the two never run at the same time.

### By hand

Copy the version from **About T3 Code**, then:

```sh
cd ~/Code/t3code
git switch ui/home-dashboard
git fetch upstream --tags
git merge --no-edit v<version>      # e.g. v0.1.16-nightly.20261209.5954
vp i
vp run typecheck
cd apps/web && vp build
git -c credential.helper= -c credential.helper='!gh auth git-credential' push
```

For live edits while working on the dashboard, run `vp run dev:web` from the repo root and paste
its Local URL into **View → Use Custom Frontend…** instead of the build folder. Switch back to
`~/Code/t3code/apps/web/dist` afterwards.

## Setting it up (done once)

1. Quit **T3 Code (Beta)**, the app this fork used to build, and delete it. It shares the bundle ID
   `com.t3tools.t3code` and `~/.t3` with the Nightly.
2. Install the newest Nightly from https://github.com/pingdotgg/t3code/releases. It has to be at
   least as new as the last merge the Beta was built from, so it can read your database. Don't open
   an older Nightly you still have.
3. Open T3, then move the background service to it: `~/.t3/bin/t3 service install`.
4. Build the frontend (`cd apps/web && vp build`), choose **View → Use Custom Frontend…**, pick
   `~/Code/t3code/apps/web/dist` and choose **Trust and Use**.

T3 Connect works with the app's own sign-in; the fork doesn't need a `.env` for it any more.

## Rules

- **Only one T3 app at a time.** Two apps on `~/.t3` at once can corrupt the database.
- **Test against a copy, never against `~/.t3`.** Dev runs of the full app use
  `vp run dev --home-dir ~/Code/t3code/.t3` (seed it with
  `vp run migrate-dev-db --base-dir ~/Code/t3code/.t3`).
- **Never `git init` or `git add` inside `~/.t3`.** It holds your database and secrets.

## If something goes wrong

**The window is blank or broken after an update.** Choose **View → Restore Bundled Frontend**;
the app owns that menu, so it works even when the page doesn't. The load error page and the crash
screen also offer **Use bundled frontend**. Fix the fork, rebuild, then pick the folder again.

**The merge has conflicts.** They usually land in `apps/web/src/components/ChatView.tsx` or
`apps/web/src/index.css`. Keep the official changes and re-apply the dashboard lines (search for
`showHomeDashboard` and `data-home-hero`). Or run `git merge --abort` and try again later.

**Drop a bad merge.** Run the `git reset --hard …` command `t3update` printed after merging (or
`git reset --hard ORIG_HEAD` right after a manual merge), then `t3update --rebuild`.

**The push is rejected with "without `workflow` scope".** The merge changed a file in
`.github/workflows/`, and your `gh` login needs permission for that. Run this once, approve it in
the browser, then push again:

```sh
gh auth refresh -h github.com -s workflow
```

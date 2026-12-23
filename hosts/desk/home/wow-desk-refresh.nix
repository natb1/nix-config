# The WoW Forever desk refresh: a headless Claude Code session that runs
# whenever a local data source changes, so no interactive session has to stay
# open. What the session does is defined by the private wow-plan repo
# (/srv/git/wow-plan, README.md "The desk refresh"); this module only decides
# when it runs, how it is started and what it may do. Nothing from the plan
# (its data, its results, its accounts, its email recipient) is in this repo.
#
# ── Once by hand ──────────────────────────────────────────────────────────────
#
# Create ~/.local/state/wow-desk-refresh/recipient, holding the address the
# refresh emails (one line). It is kept out of this public repo; the
# procedure reads it from there. Without it the service still runs, and says
# in the journal that the file is missing.
#
# ── Sources ───────────────────────────────────────────────────────────────────
#
# - TSM's AppData.lua (TradeSkillMaster_AppHelper): wow-desk-refresh-tsm.path.
# - The ForeverPlanLog addon's SavedVariables, one per WoW account, rewritten
#   on a /reload, a logout and the addon's Save scan button:
#   wow-desk-refresh-sv@<account>.path, one instance per account directory.
# - GearQuest Forever's per-character SavedVariables (the gear targets):
#   wow-desk-refresh-gq@<account>/<realm>/<character>.path, one instance per
#   character directory, started by wow-desk-refresh-accounts (the folder
#   names are found at run time, never written here). A new character is
#   watched at once: each account directory and each realm directory has a
#   path unit of its own (wow-desk-refresh-acct@, wow-desk-refresh-realm@)
#   that starts wow-desk-refresh-accounts again when an entry appears in it.
# - New sales counts (wow-sales-rp.nix's days, compared on each snapshot):
#   wow-desk-refresh-sales.path. So every figure is rewritten within minutes
#   of new data (your request of 2026-12-01: no figure stale by an hour).
#   A merge into wow-plan's main reaches desk at the next data event (every
#   run fetches main and resets the worktree to it), or at once when the
#   merging session runs `systemctl --user start wow-desk-refresh`; no timer
#   checks main.
# - A new hourly Battle.net auction snapshot: wow-desk-refresh-snapshot.service
#   runs wow-plan's forever/t52p/snapshot_watch.py, which polls the snapshot
#   of every house desk collects every minute with If-Modified-Since (an
#   unchanged one answers 304, no body) and rewrites <state dir>/snapshot when
#   one changes; wow-desk-refresh-snapshot.path watches that file. Blizzard
#   has no push, so this is the one poll left on desk; its loop also rewrites
#   the stamp when the collection fell behind (a missed event) and runs the
#   collection's hourly health check (wow-desk-collect.nix). Like wow-sales-rp, the
#   watcher is copied out of wow-plan's origin/main into its own state
#   directory (~/.local/state/wow-desk-refresh-snapshot), which the session
#   cannot write, and run from there; until it is on main, the service says so
#   and waits. It reads ~/.config/blizzard/credentials and keeps its token in
#   memory only.
#
# ── The shared window ─────────────────────────────────────────────────────────
#
# The desk view saves the window chosen on its pages in desk's local store
# (P/prefs/win.json). wow-prefs-lua.path watches that file and
# wow-prefs-lua.service runs wow-plan's `prefs_sync.py lua`, which rewrites
# the ForeverPlanLog addon's Prefs.lua, so a click on the page reaches the
# game at its next /reload without waiting for a refresh. The refresh itself
# writes the same file on every run; this unit only makes it seconds.
#
# ── The stock fast path ───────────────────────────────────────────────────────
#
# A game save should show its holdings in the Forever AH addon one /reload
# later, not after the full refresh's minute or two (wow-plan contract51
# "Desk's stock fast path"). wow-desk-stock-fast@<account>.path watches each
# account's ForeverPlanLog.lua (started by wow-desk-refresh-accounts, like
# wow-desk-refresh-sv@) and starts wow-desk-stock-fast.service, which runs
# wow-plan's `desk_refresh.py stock-fast` from the refresh's worktree: a
# pruned read of the saves' holdings and a rewrite of only those in the
# addon's Data.lua, a few seconds, no session. desk_refresh.py takes its own
# locks (stock-fast.lock for the read, ah-data.lock for the Data.lua write,
# never both at once, at most 120 seconds each), so it never fights the
# alerts run; it does nothing when no save is newer than the last one it
# read. A oneshot never runs twice at once: a save during its run is folded
# into it, so the script runs it again (three times at most) while a save
# is newer than its start. Best effort: the full refresh follows on its own
# trigger. Logs: `journalctl --user -u wow-desk-stock-fast`.
#
# ── No timers ─────────────────────────────────────────────────────────────────
#
# Your request of 2026-12-03, verbatim: "Make sure the design produces real
# time metrics on the back end and in game (synchronized on each
# reload/login/exit), nothing should be running on a periodic cron." Every run
# follows an event (a game save, a snapshot, a collection, new sales counts, a
# TSM download); wow-desk-login starts the refresh, the snapshot collection,
# the sales collector and the TSM settings copy once at each login (a boot
# catches up there); and a run re-checks its sources before it exits (below),
# so an event folded into a running one is not lost.
#
# ── Content, not mtime ────────────────────────────────────────────────────────
#
# The TSM desktop app rewrites AppData.lua every 15 minutes all day, mostly
# with the same data. So a trigger only wakes the script: it hashes what the
# refresh reads (each ForeverPlanLog.lua and GearQuestForever.lua; of
# AppData.lua only the downloadTime of the four blocks wow-plan's
# tsm_region.py reads, the region sale and stat and the realm scan stat and
# data, or the whole file if those are not found; and the snapshot stamp)
# and starts a session only when a hash differs from the last finished run's,
# kept in the state directory (source-hashes). An unchanged write costs a few
# hashes and no session. The hashes are recorded only after a session that
# finished (under steps v3, one that ran `desk_refresh.py done`; the v2
# steps stop without done on a failed run, so there any session that went
# idle counts), so a failed one leaves its sources due for the next trigger.
# `wow-desk-refresh --force` runs regardless.
#
# ── Claude blocked ────────────────────────────────────────────────────────────
#
# A session that ends on Claude's usage limit ("You've hit your weekly limit ·
# resets Nov 29, 8pm (America/New_York)") writes <state dir>/claude-blocked-until
# (an epoch: the reset time when it parses, else an hour on; a time or date
# already past is tomorrow's or next year's). Until then no session starts;
# each trigger still resets the worktree and runs the alerts (below), or the
# fast path's spooled Deal emails, and exits before the session.
#
# ── The alerts ────────────────────────────────────────────────────────────────
#
# Once wow-plan's main has `desk_refresh.py alerts` (its "desk refresh alerts
# v1" marker) and desk's local store is seeded, every trigger runs
# `desk_refresh.py alerts --tables` from the worktree first, with no session,
# in place of the fast path below: the Deal emails and the daily summary,
# written into the mail spool (../wow-mail-spool.nix) and committed to desk's
# local store once root has sent them, and the desk view's Deals tables
# (<store>/tables). A seeded store has T/_meta.json,
# T/prices_broad/_deals-rp.json and T/prices_broad/_tsm-region-0.json. Until
# it does, the fast path keeps running; a store with no T/_meta.json and a
# session cache (<state dir>/cache/have and cache/meta.json) gets one alerts
# run per trigger, which seeds the store from that cache.
# A new collection in that store (<~/.local/state/wow-store>/collected,
# written by wow-desk-collect.nix) is a trigger too. The alerts' inputs are
# the SavedVariables (mtime and size), TSM's downloadTimes, the snapshot
# stamp, the collection stamp and the newest sales count (<state
# dir>/alerts-inputs, recorded at the start of each alerts run that exits 0).
# Inputs that change while this script runs (systemd folds that start into
# the running one: a game save, a collection, a TSM download) get the alerts
# while it waits or a session runs, and otherwise before the script exits,
# which runs them again until the inputs stop changing. Inputs count as
# handled only once the alerts exit 0; an alerts run that stopped
# (exit 3) leaves it due, so it is tried again a minute later (while
# waiting) or before the exit. While a session runs, the alerts wait at most
# 5 seconds for their lock (the session's own run may hold it), so the
# session's deadline is still kept. `wow-desk-refresh --no-alerts` goes back
# to the fast path.
#
# ── Desk is the record ────────────────────────────────────────────────────────
#
# With <store>/master.json saying "desk" (wow-plan README "Desk is the
# record"), a trigger resets the worktree to main and runs the alerts, and no
# session starts. A trigger whose inputs (the alerts' inputs above, plus the
# worktree's commit and the Los Angeles date) equal those of the last alerts
# run that exited 0 (<state dir>/desk-inputs) does nothing more: a TSM rewrite
# with the same download, a stamp rewritten for a retry, a login with nothing
# new. `wow-desk-refresh --force` runs them regardless.
#
# ── Publishing only (steps v3) ────────────────────────────────────────────────
#
# Once main has "desk refresh steps v3", the session only publishes desk's
# local store and tables (prepare --steps v3); it never emails, so it gets no
# Gmail tool and is not told the recipient (the fast path's and the quick
# table's short sessions keep both). Sessions are then coalesced:
# - an email the alerts got sent (a new file in the spool's sent/ during
#   `desk_refresh.py alerts`, listed in <state dir>/sent-unpublished) that
#   no session started after it has published: at once (a session's own
#   emails are in what it publishes, so they never cause a repass);
# - a game save: after the settle, and at least 10 minutes after the last
#   session's start (the script waits, running the alerts meanwhile);
# - new data only (a snapshot, TSM): while you play (a WoW Forever client
#   running, or a save in the last two hours) at most every 30 minutes,
#   otherwise only once nothing was published for 3 hours; a deferred
#   publish leaves its sources due;
# - one repass at most, and only for a save or an email during the run (or a
#   refused write). The quick table is not used: the save's session is it.
#
# ── Why a template for the accounts ───────────────────────────────────────────
#
# PathChanged= takes no glob, and the account directory names are game
# account ids, which stay out of this public repo. So the per-account path
# unit is a template, and wow-desk-refresh-accounts.service starts one
# instance for each WTF/Account/<account> directory, whether or not its
# SavedVariables exist yet (a path unit on a missing file watches the nearest
# existing parent and fires when the file appears), and one for each
# <account>/<realm>/<character> directory, whether or not its SavedVariables
# exist yet. It runs at login, when WTF/Account itself changes
# (wow-desk-refresh-accounts.path), when an account or realm directory gains
# an entry (wow-desk-refresh-acct@ and wow-desk-refresh-realm@, which it
# starts; a new realm or character), and with every refresh run (Wants=). It
# also starts tsm-history.nix's fpl-history@<account>.path, the price
# history's archive of each account's ForeverPlanLog.lua.
# Watching the file rather than its directory means other addons' files never
# fire it. The instances are started, not enabled, so they last until logout.
#
# ── Debounce and no overlap ───────────────────────────────────────────────────
#
# One logout writes every character's files within seconds. Once a hash has
# changed, the service waits until no source has been written for 10 seconds
# (at most 15 minutes), hashes again and starts the session. A trigger while
# the service is running starts nothing, because systemd does not start a unit
# that is already activating; the run checks before exiting whether a hash
# changed during it and goes again (up to three passes). It also goes again
# when the run left <state dir>/retry: a refused batch (a version conflict
# with another writer) ends a run early, and the next pass reads in full. A
# flock covers a manual run from a shell (`wow-desk-refresh`) alongside the
# service. There is no fallback timer: see "No timers" above.
#
# ── The fast path ─────────────────────────────────────────────────────────────
#
# Market deals may last minutes, so a new snapshot is analysed before anything
# else (wow-plan README "The desk refresh", "The fast path"). When the
# snapshot's hash differs from the one the fast path last ran on
# (<state dir>/fast-snapshot), the script runs wow-plan's
# `desk_refresh.py fast` from the worktree itself (no session): checked right
# after each pass's worktree reset, again after its settle (a snapshot that
# landed meanwhile) and once after the third pass, so each new snapshot gets
# it once, before any full session that reads it. It is a few seconds
# of analysis on the last run's cached reads and the new snapshot. It is best
# effort and exits 0 on its own failures; the script guards it as well, so
# the full run always follows. When it finds a Deal email due it either
# - writes it into the mail spool (../wow-mail-spool.nix), which root sends
#   within seconds, with no session; the script then waits (2.5 minutes at
#   most) for the file to leave the spool, so the full run sees whether it
#   went (wow-plan counts it as sent only from sent/; failed or rejected, the
#   full run's own email sends the deal); or, with no spool,
# - writes <state dir>/fast/steps.txt: a short session (10-minute deadline)
#   is started with that text as its prompt, to send the one email, and
#   waited for.
# Then the full session runs as before. A main whose desk_refresh.py lacks
# the fast steps marker gets no fast path. `wow-desk-refresh --no-fast` (or
# fastPath = false below) turns it off.
#
# ── The quick table ───────────────────────────────────────────────────────────
#
# A game save (a /reload after an auction scan) should reach the Deals page
# in about a minute and a half, not after the full session's reads and
# writes (wow-plan README "The desk refresh", "The quick table"). When the
# hashes of the SavedVariables (each ForeverPlanLog.lua and
# GearQuestForever.lua) differ from both the last finished run's and the ones
# the quick table last ran on (<state dir>/quick-sv), the script runs
# wow-plan's `desk_refresh.py quick` from the worktree (no session) after the
# settle, before the full session: about 20 seconds of export and analysis on
# the last run's cached reads and the live snapshot. When it leaves
# <state dir>/quick/steps.txt (a table that differs from the page's), a short
# session (5-minute deadline) uploads the table and points the page at it.
# Then the full session runs as before. Best effort, like the fast path: a
# failure never stops the full run. A main whose desk_refresh.py lacks the
# quick steps marker gets none. `wow-desk-refresh --no-quick` (or
# quickPath = false below) turns it off.
#
# ── Why a background session, not `claude -p` ─────────────────────────────────
#
# Probed 2026-11-21 with claude-code 2.1.326, in a fresh worktree of
# wow-plan: a `claude -p` session has the claude.ai Gmail connector but no
# Artifact or ArtifactData tools, and the refresh writes to an artifact's
# database. A background session (`claude --bg`, hosted by claude-daemon.service,
# modules/home/claude-daemon.nix) has all three. So the service starts one,
# waits for it to finish, copies its last message to the journal, then stops
# it and removes it from the session list (`claude agents`).
#
# Finished means the session's `status` (from `claude agents --json --all`)
# went from busy to idle, or the session exited (no status). For the steps
# v3 full session, idle counts only once its transcript shows
# `desk_refresh.py done` ran (or the usage limit); an idle one that has not
# run done (one stopped mid-run) is polled to the deadline. Its
# `state` is the post-turn verdict and can stay "working" on an idle
# session, so it is not used.
#
# Because the session lives in the daemon's cgroup, TimeoutStartSec cannot kill
# it; the script stops it itself (`claude stop`) at its 30-minute deadline, and
# on any exit, error or signal before it was removed. The daemon has
# NoNewPrivileges and no setuid wrappers on PATH, so the session gets no root.
#
# ── Permissions ───────────────────────────────────────────────────────────────
#
# The session gets exactly the grants on its own command line, nothing from
# the user's or the repo's settings files:
# - `--setting-sources local` drops ~/.claude/settings.json (whose allow
#   rules include git commit and push and gh) and wow-plan's checked-in
#   .claude/settings.json. The worktree is cleaned each run, so it has no
#   .claude/settings.local.json, and the session may not write one.
# - `--settings` loads the settings below from the store: the allow list, the
#   deny list and a PreToolUse hook. The hook refuses every Artifact delete,
#   and every Bash command except the three desk_refresh.py steps (prepare, run, done), written
#   plainly (no ; & | $ ` ( ) < > \ or newline). Claude Code would otherwise
#   run read-only commands such as ls or cat without a rule.
# - `--permission-mode dontAsk`: nothing prompts (no one is there to answer),
#   and anything not allowed is denied rather than run.
#
# ── The prompt ────────────────────────────────────────────────────────────────
#
# wow-plan's `desk_refresh.py prepare` prints the run's steps, filled in, so
# the session reads nothing else (wow-plan README "The desk refresh"). The
# prompt says to follow them when the worktree's desk_refresh.py has the
# steps marker; an older main gets the README prompt as before.
#
# ── The worktree ──────────────────────────────────────────────────────────────
#
# Every run uses the one worktree /srv/git/wow-plan/.claude/worktrees/desk-refresh,
# detached at origin/main and cleaned (checkout --force, clean -ffdx), so it
# runs the merged procedure, not whatever the main checkout has, and
# ~/.claude/projects keeps one directory for it. It is reset only when no
# live session has its cwd there: a busy one makes the run wait for the next
# trigger, and an idle leftover from a killed run is stopped and removed first.
# The worktree is kept between runs. The procedure's own state between runs
# belongs in ~/.local/state/wow-desk-refresh, which the session is told.
#
# Logs: `journalctl --user -u wow-desk-refresh`. The full transcript stays in
# ~/.claude/projects/ (`claude --resume` lists it).

{ config, pkgs, lib, ... }:

let
  forever = "/srv/games/wow/_forever_";
  appData = "${forever}/Interface/AddOns/TradeSkillMaster_AppHelper/AppData.lua";
  accounts = "${forever}/WTF/Account";
  repo = "/srv/git/wow-plan";
  worktree = "${repo}/.claude/worktrees/desk-refresh";
  stateDir = "${config.home.homeDirectory}/.local/state/wow-desk-refresh";
  prompt = "Run the desk refresh exactly as README.md 'The desk refresh' says.";
  promptSteps = "Run the desk refresh: run the command python3 -I forever/t52p/desk_refresh.py prepare and follow the steps it prints, exactly.";
  stepsMarker = "desk refresh steps v2";
  # Steps v3 (see "Publishing only" above): the session publishes and never
  # emails, so it gets no Gmail and no recipient.
  promptStepsV3 = "Run the desk refresh: run the command python3 -I forever/t52p/desk_refresh.py prepare --steps v3 and follow the steps it prints, exactly.";
  stepsV3Marker = "desk refresh steps v3";
  # The Claude-free alerts (see "The alerts" above), in place of the fast path.
  alertsMarker = "desk refresh alerts v1";
  store = "${config.home.homeDirectory}/.local/state/wow-store";
  # wow-sales-rp.nix's daily sales counts, which the alerts export each run
  salesDays = "${config.home.homeDirectory}/.local/state/wow-sales-rp/days";
  # The fast path (see above); false puts --no-fast on the service's command line.
  fastPath = true;
  fastMarker = "desk refresh fast steps v1";
  # The quick table (see above); false puts --no-quick on the command line.
  quickPath = true;
  quickMarker = "desk refresh quick steps v1";
  spool = "${stateDir}/mail-spool";
  snapshotState = "${config.home.homeDirectory}/.local/state/wow-desk-refresh-snapshot";
  step = "python3 -I forever/t52p/desk_refresh.py";
  # The shared window (see above).
  prefsState = "${config.home.homeDirectory}/.local/state/wow-prefs-lua";
  prefsRecord = "${store}/P/prefs/win.json";
  prefsOut = "${forever}/Interface/AddOns/ForeverPlanLog/Prefs.lua";

  # The planning scripts need numpy and scipy, which the user profile's
  # python3 does not carry. The refresh script puts this one first on its own
  # PATH, so every python3 it runs has them; the profile's python3 and the
  # services' PATH (which must hold no store path) are left alone.
  python = pkgs.python3.withPackages (ps: [ ps.numpy ps.scipy ps.tzdata ]);

  # Stable anchors only, as in claude-daemon.nix; no /run/wrappers/bin.
  path = lib.concatStringsSep ":" (lib.unique [
    "${config.home.profileDirectory}/bin"
    "/etc/profiles/per-user/${config.home.username}/bin"
    "/run/current-system/sw/bin"
  ]);

  # The PreToolUse hook (see Permissions above). Exit 2 blocks the call and
  # shows the session the message.
  guard = pkgs.writeShellApplication {
    name = "wow-desk-refresh-guard";
    runtimeInputs = [ pkgs.jq ];
    text = ''
      input=$(cat)
      block() { echo "wow-desk-refresh: $1" >&2; exit 2; }
      case "$(jq -r '.tool_name // ""' <<<"$input")" in
        Artifact)
          [ "$(jq -r '.tool_input.action // "publish"' <<<"$input")" != delete ] ||
            block "the desk refresh never deletes an artifact or an asset"
          ;;
        Bash)
          cmd=$(jq -r '.tool_input.command // ""' <<<"$input")
          if [[ $cmd == *[\;\&\|\`\$\(\)\<\>\\]* || $cmd == *$'\n'* ]]; then
            block "only plain '${step} prepare', '${step} run ...' and '${step} done ...' commands, from the worktree root, with no other shell syntax"
          fi
          case "$cmd" in
            "${step} prepare" | "${step} prepare "* | "${step} run" | "${step} run "* | "${step} done" | "${step} done "*) ;;
            *) block "Bash may only run '${step} prepare', '${step} run ...' and '${step} done ...'" ;;
          esac
          ;;
      esac
      exit 0
    '';
  };

  # Absolute paths in permission rules start with // (a single / is relative
  # to the settings file).
  mkSettings = name: gmail: pkgs.writeText name (builtins.toJSON {
    disableBypassPermissionsMode = "disable";
    permissions = {
      defaultMode = "dontAsk";
      allow = [
        "ArtifactData"
        "Artifact"
      ] ++ lib.optional gmail "mcp__claude_ai_Gmail__send_message" ++ [
        "ToolSearch"
        "Read"
        "Edit(/${stateDir}/**)"
        "Write(/${stateDir}/**)"
        "Edit(/${worktree}/**)"
        "Write(/${worktree}/**)"
        "Bash(${step} prepare:*)"
        "Bash(${step} run:*)"
        "Bash(${step} done:*)"
      ];
      deny = [
        "Bash(git:*)"
        "Bash(gh:*)"
        "Edit(/${worktree}/.claude/**)"
        "Write(/${worktree}/.claude/**)"
        "Edit(/${worktree}/.git)"
        "Write(/${worktree}/.git)"
        "Edit(/${spool}/**)"
        "Write(/${spool}/**)"
        "Read(~/.config/blizzard/**)"
        "Read(~/.claude/.credentials.json)"
        "Read(~/.ssh/**)"
      ];
    };
    hooks.PreToolUse = [{
      matcher = "^(Artifact|Bash)$";
      hooks = [{ type = "command"; command = "${guard}/bin/wow-desk-refresh-guard"; }];
    }];
  });
  settings = mkSettings "wow-desk-refresh-settings.json" true;
  settingsV3 = mkSettings "wow-desk-refresh-settings-v3.json" false;

  mkSystemPrompt = recipient: lib.concatStringsSep " " ([
    "This is an unattended desk refresh started by wow-desk-refresh.service."
    "No one is watching and nothing can be asked: finish, or stop and say why."
    "The state directory is ${stateDir}: keep the procedure's state between runs there."
  ] ++ lib.optional recipient "The email recipient is the one line of ${stateDir}/recipient." ++ [
    "Bash may run only '${step} prepare', '${step} run ...' and '${step} done ...', from the worktree root, with no cd, pipes, redirects or other shell syntax."
    "Write only under the state directory (never its mail-spool) or this worktree. Never delete an artifact or an asset."
  ]);

  # The session's command line, as a list; the flake check reads it back from
  # the built script.
  mkClaudeArgs = set: recipient: [
    "--bg"
    "--permission-mode" "dontAsk"
    "--setting-sources" "local"
    "--settings" "${set}"
    "--append-system-prompt" (mkSystemPrompt recipient)
  ];
  claudeArgs = mkClaudeArgs settings true;
  claudeArgsV3 = mkClaudeArgs settingsV3 false;

  refresh = pkgs.writeShellApplication {
    name = "wow-desk-refresh";
    runtimeInputs = [ pkgs.coreutils pkgs.diffutils pkgs.findutils pkgs.gnugrep pkgs.gnused pkgs.git pkgs.jq pkgs.procps pkgs.systemd pkgs.util-linux ];
    text = ''
      force=0 fast=1 quick=1 alerts=1
      for arg in "$@"; do
        case "$arg" in
          --force) force=1 ;;
          --no-fast) fast=0 ;;
          --no-quick) quick=0 ;;
          --no-alerts) alerts=0 ;;
          *) echo "usage: wow-desk-refresh [--force] [--no-fast] [--no-quick] [--no-alerts]" >&2; exit 2 ;;
        esac
      done
      # The WOW_DESK_REFRESH_* overrides are for the flake check, which runs
      # this script on a scratch state dir, worktree and repo.
      state=''${WOW_DESK_REFRESH_STATE:-${lib.escapeShellArg stateDir}}
      wt=''${WOW_DESK_REFRESH_WORKTREE:-${lib.escapeShellArg worktree}}
      repo=''${WOW_DESK_REFRESH_REPO:-${lib.escapeShellArg repo}}
      accounts=''${WOW_DESK_REFRESH_ACCOUNTS:-${lib.escapeShellArg accounts}}
      store=''${WOW_DESK_REFRESH_STORE:-${lib.escapeShellArg store}}
      sales_days=''${WOW_DESK_REFRESH_SALES_DAYS:-${lib.escapeShellArg salesDays}}
      appdata=''${WOW_DESK_REFRESH_APPDATA:-${lib.escapeShellArg appData}}
      # The full session's deadline, in seconds.
      full_limit=''${WOW_DESK_REFRESH_DEADLINE:-1800}
      spool="$state/mail-spool"
      mkdir -p "$state"
      hashes="$state/source-hashes"
      blocked_file="$state/claude-blocked-until"
      claude_args=(${lib.escapeShellArgs claudeArgs})
      claude_args_v3=(${lib.escapeShellArgs claudeArgsV3})
      # The usage limit's reset time is given in New York time.
      export TZDIR=${pkgs.tzdata}/share/zoneinfo
      # The flake check points WOW_DESK_REFRESH_PYBIN at its python3 stub.
      export PATH="''${WOW_DESK_REFRESH_PYBIN:-${python}/bin}:$PATH"

      exec 9>"''${XDG_RUNTIME_DIR:-/tmp}/wow-desk-refresh.lock"
      if ! flock -n 9; then
        echo "another desk refresh is running; this trigger is covered by it"
        exit 0
      fi

      # Whether the worktree's desk_refresh.py (wow-plan main) has a marker.
      has() { grep -qF "$1" "$wt/forever/t52p/desk_refresh.py" 2>/dev/null; }
      v3() { has ${lib.escapeShellArg stepsV3Marker}; }
      # A seeded store (see "The alerts" above): the alerts replace the fast
      # path only then.
      seeded() {
        [ -s "$store/T/_meta.json" ] && [ -s "$store/T/prices_broad/_deals-rp.json" ] &&
          [ -s "$store/T/prices_broad/_tsm-region-0.json" ]
      }
      alerts_on() { [ "$alerts" = 1 ] && has ${lib.escapeShellArg alertsMarker} && seeded; }
      # A store the alerts can seed from the last session's cache.
      seedable() {
        [ "$alerts" = 1 ] && has ${lib.escapeShellArg alertsMarker} && [ ! -e "$store/T/_meta.json" ] &&
          [ -d "$state/cache/have" ] && [ -s "$state/cache/meta.json" ]
      }

      # Each account's ForeverPlanLog.lua, and each character's
      # GearQuestForever.lua (the gear targets the refresh exports).
      svs() {
        shopt -s nullglob
        local f=("$accounts"/*/SavedVariables/ForeverPlanLog.lua
          "$accounts"/*/*/*/SavedVariables/GearQuestForever.lua)
        shopt -u nullglob
        [ "''${#f[@]}" = 0 ] || printf '%s\n' "''${f[@]}"
      }

      # What the refresh reads: each file svs lists whole; of TSM's
      # AppData.lua, the downloadTime of the four blocks tsm_region.py reads
      # (its region sale and stat, and its realm scan stat and data), or the
      # whole file if its format changed; and the snapshot stamp.
      current_hashes() {
        local f h
        while read -r f; do
          sha256sum "$f"
        done < <(svs)
        tsm_line
        if [ -f "$state/snapshot" ]; then
          h=$(sha256sum <"$state/snapshot")
          echo "''${h%% *}  Battle.net snapshot"
        fi
      }
      tsm_line() {
        local h
        [ -f "$appdata" ] || return 0
        h=$(grep -oE 'LoadData\("AUCTIONDB_(REGION_SALE|REGION_STAT|NON_COMMODITY_SCAN_STAT|NON_COMMODITY_DATA)","[^"]+",\[\[return \{downloadTime=[0-9]+' "$appdata" | sort | sha256sum) ||
          h=$(sha256sum <"$appdata")
        echo "''${h%% *}  TSM region data"
      }

      # The alerts' inputs (see "The alerts" above): cheap enough for the
      # polling loops (the SavedVariables by mtime and size, not hashed).
      alert_inputs() {
        svs | xargs -r -d '\n' stat -c '%Y %s  %n' 2>/dev/null || true
        tsm_line
        printf '%s  Battle.net snapshot\n' "$(cat "$state/snapshot" 2>/dev/null || true)"
        printf '%s  collection\n' "$(cat "$store/collected" 2>/dev/null || true)"
        printf '%s  sales\n' "$(sales_stamp)"
      }
      # Desk is the record (see above): the inputs, the worktree's commit and
      # the Los Angeles date (the nightly backup, the daily summary).
      desk_inputs() {
        alert_inputs
        printf '%s  main\n' "$(git -C "$wt" rev-parse HEAD 2>/dev/null || true)"
        printf '%s  day\n' "$(TZ=America/Los_Angeles date +%F)"
      }

      newest() {
        local n
        n=$({ svs; echo "$appdata"; } | xargs -d '\n' stat -c %Y 2>/dev/null | sort -n | tail -1) || true
        echo "''${n:-0}"
      }

      # Debounce: wait for 10 quiet seconds, at most 15 minutes. A /reload writes its
      # file in one go, and a logout writes every account's files within seconds.
      settle() {
        local t0 now
        t0=$(date +%s)
        while now=$(date +%s); [ $((now - $(newest))) -lt 10 ] && [ $((now - t0)) -lt 900 ]; do
          sleep 2
        done
      }

      unchanged() {
        [ "$force" = 0 ] && [ -f "$hashes" ] && [ "$1" = "$(cat "$hashes")" ]
      }

      # Claude's usage limit (see "Claude blocked" above): while
      # <state>/claude-blocked-until (an epoch) is in the future, no session.
      blocked() {
        local till
        till=$(cat "$blocked_file" 2>/dev/null) || return 1
        [[ $till =~ ^[0-9]+$ ]] && [ "$(date +%s)" -lt "$till" ]
      }
      limit_hit() { grep -qE 'hit your .*limit' <<<"$1"; }
      # note_limit MESSAGE: the reset time in "resets Nov 29, 8pm
      # (America/New_York)" or "resets 8pm (America/New_York)", else an hour.
      # A time already past is tomorrow's ("resets 1am" read at 23:10), and a
      # date already past is next year's ("Jan 2" read in December).
      note_limit() {
        local when till now later
        now=$(date +%s) till=""
        when=$(sed -n 's/.*resets \(.*\) (America\/New_York).*/\1/p' <<<"$1" | head -1 | tr -d ,)
        [ -z "$when" ] || till=$(date -d "TZ=\"America/New_York\" $when" +%s 2>/dev/null) || till=""
        if [ -n "$till" ] && [ "$till" -le "$now" ]; then
          if [[ $when =~ [A-Za-z]{3} ]]; then later="next year"; else later="tomorrow"; fi
          till=$(date -d "TZ=\"America/New_York\" $when $later" +%s 2>/dev/null) || till=""
        fi
        if [ -z "$till" ] || [ "$till" -le "$now" ] || [ "$till" -gt $((now + 8 * 86400)) ]; then
          till=$((now + 3600))
        fi
        echo "$till" >"$blocked_file"
        echo "Claude's usage limit is reached; no session until $(date -d "@$till" '+%F %T %Z') (the alerts still run)"
      }

      # The session started by this run, until it is removed. Stopped on any
      # exit, so it never outlives the script (it lives in the daemon's cgroup).
      id=""
      finish_session() {
        [ -n "$id" ] || return 0
        claude stop "$id" >/dev/null 2>&1 || true
        claude rm "$id" >/dev/null 2>&1 || true
        echo "session $id stopped and removed"
        id=""
      }
      # On every exit but a signal: the alerts for a collection that landed
      # while this run was active (systemd folds that trigger into this run).
      on_exit() {
        local rc=$?
        finish_session
        [ "$rc" = 143 ] || ! declare -F final_alerts >/dev/null || final_alerts
      }
      trap on_exit EXIT
      trap 'exit 143' TERM INT HUP

      # Reset the worktree, but only when no live session has its cwd there.
      prepare_worktree() {
        local json busy idle i
        json=$(claude agents --json) || { echo "claude agents failed; not touching $wt"; return 1; }
        busy=$(jq -r --arg w "$wt" '[.[] | select((.cwd // "") as $c | $c == $w or ($c | startswith($w + "/")))
          | select(.kind != "background" or .status == "busy") | .id // .sessionId] | join(" ")' <<<"$json")
        if [ -n "$busy" ]; then
          echo "a session is still running in $wt ($busy); leaving it, the next trigger tries again"
          exit 0
        fi
        idle=$(jq -r --arg w "$wt" '.[] | select((.cwd // "") as $c | $c == $w or ($c | startswith($w + "/")))
          | select(.kind == "background") | .id' <<<"$json")
        for i in $idle; do
          echo "stopping leftover idle session $i in $wt"
          claude stop "$i" >/dev/null 2>&1 || true
          claude rm "$i" >/dev/null 2>&1 || true
        done
        git -C "$repo" fetch --quiet origin main
        # grep without -q reads the whole list: -q exits at the match, git
        # dies of SIGPIPE on the worktrees listed after it, and pipefail
        # turns that into "not a worktree".
        if git -C "$repo" worktree list --porcelain | grep -xF "worktree $wt" >/dev/null; then
          git -C "$wt" checkout --quiet --force --detach origin/main
          git -C "$wt" clean -ffdxq
        else
          git -C "$repo" worktree prune
          if [ -e "$wt" ]; then
            echo "$wt exists but is not a worktree of $repo; remove it by hand"
            return 1
          fi
          git -C "$repo" worktree add --quiet --detach "$wt" origin/main
        fi
        echo "worktree $wt at $(git -C "$wt" rev-parse --short HEAD)"
        if ! grep -qE '^#{2,4} The desk refresh' "$wt/README.md"; then
          echo "wow-plan main has no 'The desk refresh' section in README.md; not starting a session"
          return 1
        fi
      }

      # The Claude-free alerts (see "The alerts" above): on every trigger,
      # and while this run waits, on each new collection
      # (<store>/collected), so a snapshot is never left for the next
      # trigger. desk_refresh.py takes its own lock, so one beside a
      # session's run is safe.
      # Each email these alerts got sent (a new file in the spool's sent/) is
      # listed in <state>/sent-unpublished until a session that started
      # after it published (email_new below); a session's own emails and the
      # health emails (<UTC>-health.eml, wow-desk-collect.nix) are not listed.
      alerts_ran=0 alerts_failed_at=0
      sent_names() {
        find "$spool/sent" -maxdepth 1 -name '*.eml' ! -name '*-health.eml' -printf '%f\n' 2>/dev/null | sort || true
      }
      # run_alerts [LOCK_TIMEOUT]: the alerts, with the Deals tables. The
      # collection they ran on is recorded as handled only after exit 0
      # (desk_refresh.py exits 3 when the alerts stopped or failed), so a
      # stopped run leaves it due. Fails when the alerts did not exit 0.
      # New sales counts (wow-sales-rp's days, the newest file's mtime)
      # count as a collection too, kept in <state>/alerts-sales.
      sales_stamp() {
        find "$sales_days" -maxdepth 1 -type f -name '*.json' -printf '%T@\n' 2>/dev/null | sort -n | tail -1 || true
      }
      run_alerts() {
        local before stamp sstamp inputs dinputs rc=0
        local -a lock=()
        [ -z "''${1:-}" ] || lock=(--lock-timeout "$1")
        alerts_ran=1
        stamp=$(cat "$store/collected" 2>/dev/null || true)
        sstamp=$(sales_stamp)
        inputs=$(alert_inputs)
        dinputs=$(desk_inputs)
        before=$(sent_names)
        echo "alerts: desk_refresh.py alerts --tables ''${lock[*]}"
        (cd "$wt" && python3 -I forever/t52p/desk_refresh.py alerts --tables "''${lock[@]}") || rc=$?
        comm -13 <(printf '%s\n' "$before" | sed '/^$/d') <(sent_names) >>"$state/sent-unpublished"
        if [ "$rc" = 0 ]; then
          printf '%s\n' "$stamp" >"$state/alerts-collected"
          printf '%s\n' "$sstamp" >"$state/alerts-sales"
          printf '%s\n' "$inputs" >"$state/alerts-inputs"
          printf '%s\n' "$dinputs" >"$state/desk-inputs"
          alerts_failed_at=0
          return 0
        fi
        echo "alerts stopped (exit $rc); the collection stays due and they run again"
        alerts_failed_at=$(date +%s)
        return 1
      }
      alerts_due() {
        alerts_on && [ "$(alert_inputs)" != "$(cat "$state/alerts-inputs" 2>/dev/null || true)" ]
      }
      # From the polling loops (a session's, the save's wait): a lock wait of
      # 5 seconds at most, so a session's own run holding alert.lock never
      # holds up the deadline; after a stopped run, again a minute later.
      maybe_alerts() {
        alerts_due || return 0
        [ $(($(date +%s) - alerts_failed_at)) -ge 60 ] || return 0
        run_alerts 5 || true
      }
      # Before exiting: until the inputs stop changing (5 runs at most; two
      # stopped runs end it, and the next trigger runs them again).
      final_alerts() {
        local i failed=0
        for i in 1 2 3 4 5; do
          alerts_due || return 0
          echo "alerts: an input changed during this run (a save, a collection, a TSM download), or the last alerts stopped"
          run_alerts || failed=$((failed + 1))
          [ "$failed" -lt 2 ] || return 0
        done
      }

      # last_text TRANSCRIPT: the session's last assistant text.
      last_text() {
        jq -rs '[.[] | select(.type == "assistant") | .message.content[]? | select(.type == "text") | .text] | last // ""' "$1"
      }
      # session_done TRANSCRIPT: whether the session ran desk_refresh.py done.
      session_done() {
        jq -es 'any(.[]; .type == "assistant" and any(.message.content[]?;
          .type == "tool_use" and ((.input.command // "") | test("desk_refresh\\.py done"))))' "$1" >/dev/null 2>&1
      }

      # run_session [PROMPT NAME SECONDS]: the full refresh's session by
      # default; the fast path and the quick table pass their own prompt,
      # name and deadline. Fails when the session did not finish: the usage
      # limit, the deadline, no transcript, or (the v3 full session) no
      # `desk_refresh.py done`.
      run_session() {
        local out json rec st sid seen t0 now deadline transcript result p name limit waiting gated
        local -a use=("''${claude_args[@]}")
        if blocked; then
          echo "no session: Claude is blocked until $(date -d "@$(cat "$blocked_file")" '+%F %T %Z')"
          return 1
        fi
        # Only the v3 full session publishes without Gmail, and only it must
        # run `desk_refresh.py done` to count as finished (the v2 steps stop
        # without done on a failed run). The fast path and the quick table
        # keep Gmail and the recipient: the fast steps may send by Gmail.
        p=${lib.escapeShellArg prompt} name=desk-refresh limit=$full_limit gated=0
        if [ "$#" = 3 ]; then
          p=$1 name=$2 limit=$3
        elif v3; then
          use=("''${claude_args_v3[@]}") p=${lib.escapeShellArg promptStepsV3} gated=1
          touch "$state/session-started"
          cp "$state/sent-unpublished" "$state/sent-at-start" 2>/dev/null || : >"$state/sent-at-start"
        else
          has ${lib.escapeShellArg stepsMarker} && p=${lib.escapeShellArg promptSteps}
          touch "$state/session-started"
        fi
        if [ "$gated" = 0 ] && [ ! -s "$state/recipient" ]; then
          echo "warning: $state/recipient is missing; the refresh has no one to email"
        fi
        # --bg picks the session id itself (it ignores --session-id) and
        # prints it: "backgrounded · <id> · <name>".
        out=$(cd "$wt" && claude "''${use[@]}" -n "$name-$(date +%H%M)" "$p" </dev/null 2>&1) ||
          { printf '%s\n' "$out"; return 1; }
        id=$(sed -n 's/^backgrounded · \([0-9a-f]*\).*/\1/p' <<<"$out" | head -1)
        if [ -z "$id" ]; then
          printf 'could not start the session:\n%s\n' "$out"
          return 1
        fi
        echo "session $id started"
        t0=$(date +%s) deadline=$(($(date +%s) + limit)) sid="" seen=0 json="" transcript="" waiting=0
        # Finished once `status` is idle after it was seen busy (for the v3
        # full session, only once the transcript shows `desk_refresh.py done`
        # ran, or the usage limit), or once the session has exited (no
        # status). An idle v3 session that has not run done (one stopped
        # mid-run) is polled to the deadline.
        # Before it is first seen busy, only after two minutes, so a session
        # still starting up is not taken for a finished one. A failed or
        # garbled poll is retried.
        while :; do
          now=$(date +%s)
          if [ "$now" -ge "$deadline" ]; then
            echo "deadline reached; stopping session $id"
            finish_session
            return 1
          fi
          if json=$(claude agents --json --all 2>/dev/null) &&
             rec=$(jq -ce --arg i "$id" 'map(select(.id == $i)) | .[0]' <<<"$json" 2>/dev/null); then
            sid=$(jq -r '.sessionId // empty' <<<"$rec")
            st=$(jq -r '.status // ""' <<<"$rec")
            if [ "$st" = busy ]; then
              seen=1
            elif [ -z "$st" ] && { [ "$seen" = 1 ] || [ $((now - t0)) -ge 120 ]; }; then
              break
            elif [ "$st" = idle ] && { [ "$seen" = 1 ] || [ $((now - t0)) -ge 120 ]; }; then
              [ "$gated" = 1 ] || break
              [ -n "$transcript" ] || [ -z "$sid" ] ||
                transcript=$(find "$HOME/.claude/projects" -name "$sid.jsonl" -print -quit)
              if [ -n "$transcript" ] && { session_done "$transcript" || limit_hit "$(last_text "$transcript")"; }; then
                break
              fi
              if [ "$waiting" = 0 ]; then
                echo "session $id is idle but has not run desk_refresh.py done; polling it to the deadline"
                waiting=1
              fi
            fi
          elif jq -e 'type == "array"' <<<"$json" >/dev/null 2>&1 && [ $((now - t0)) -ge 120 ]; then
            echo "session $id is no longer listed"
            break
          fi
          maybe_alerts
          sleep 5
        done
        [ -n "$transcript" ] || [ -z "$sid" ] ||
          transcript=$(find "$HOME/.claude/projects" -name "$sid.jsonl" -print -quit)
        if [ -n "$transcript" ] && result=$(last_text "$transcript"); then
          echo "session $id ended; its last message:"
          printf '%s\n' "$result"
          finish_session
          if limit_hit "$result"; then
            note_limit "$result"
            return 1
          fi
          if [ "$gated" = 1 ] && ! session_done "$transcript"; then
            echo "session $id ended without running desk_refresh.py done"
            return 1
          fi
        else
          echo "session $id ended but its transcript could not be read"
          finish_session
          return 1
        fi
      }

      # The snapshot's hash line, and the one the fast path last ran on
      # (<state dir>/fast-snapshot). Checked at each pass's start, again after
      # the settle (a snapshot that landed during it) and once after the last
      # pass, so every new snapshot gets the fast path once.
      snap_hash() { grep ' Battle.net snapshot$' <<<"$(current_hashes)" || true; }
      snapshot_new() {
        local now
        now=$(snap_hash)
        [ -n "$now" ] && [ "$now" != "$(cat "$state/fast-snapshot" 2>/dev/null || true)" ]
      }

      # The fast path (see "The fast path" above). Never stops the full run.
      fast_path() {
        local h ready i
        h=$(snap_hash)
        printf '%s\n' "$h" >"$state/fast-snapshot"
        if ! has ${lib.escapeShellArg fastMarker}; then
          echo "fast path: wow-plan main has no fast path yet; the full run sends"
          return 0
        fi
        rm -f "$state/fast/steps.txt"
        echo "fast path: a new snapshot; desk_refresh.py fast"
        (cd "$wt" && python3 -I forever/t52p/desk_refresh.py fast) || echo "fast path failed; the full run sends"
        if [ -s "$state/fast/steps.txt" ]; then
          echo "fast path: a Deal email is due; a short session sends it"
          run_session "$(cat "$state/fast/steps.txt")" desk-refresh-fast 600 ||
            echo "fast path: the session failed; the full run sends what is still due"
          rm -f "$state/fast/steps.txt"
        fi
        # A spooled email: wait (2.5 minutes at most) for root's sender to move
        # it to sent/, failed/ or rejected/, so the full run sees how it went
        # (deals_rp.py counts it as sent only from sent/).
        for i in $(seq 75); do
          shopt -s nullglob
          ready=("$spool"/[!.]*.eml)
          shopt -u nullglob
          [ "''${#ready[@]}" != 0 ] || break
          [ "$i" != 1 ] || echo "fast path: waiting for the mail spool to send ''${#ready[@]} file(s)"
          sleep 2
        done
      }
      # The alerts replace the fast path once main has them and the store is
      # seeded.
      maybe_fast() {
        if [ "$fast" = 1 ] && ! alerts_on && snapshot_new; then fast_path; fi
      }

      # The quick table (see "The quick table" above): the SavedVariables'
      # hash lines, against the last finished run's and the ones the quick
      # table last ran on (<state dir>/quick-sv). Never stops the full run.
      sv_lines() { grep -v -e ' TSM region data$' -e ' Battle.net snapshot$' || true; }
      quick_path() {
        printf '%s\n' "$1" >"$state/quick-sv"
        if ! has ${lib.escapeShellArg quickMarker}; then
          echo "quick table: wow-plan main has no quick table yet; the full run uploads it"
          return 0
        fi
        rm -f "$state/quick/steps.txt"
        echo "quick table: a game save; desk_refresh.py quick"
        (cd "$wt" && python3 -I forever/t52p/desk_refresh.py quick) || echo "quick table failed; the full run uploads it"
        if [ -s "$state/quick/steps.txt" ]; then
          echo "quick table: a new table; a short session uploads it"
          run_session "$(cat "$state/quick/steps.txt")" desk-refresh-quick 300 ||
            echo "quick table: the session failed; the full run uploads the table"
          rm -f "$state/quick/steps.txt"
        fi
      }
      maybe_quick() {
        local now
        [ "$quick" = 1 ] || return 0
        now=$(current_hashes | sv_lines)
        [ -n "$now" ] || return 0
        [ "$now" != "$(sv_lines <"$hashes" 2>/dev/null)" ] || return 0
        [ "$now" != "$(cat "$state/quick-sv" 2>/dev/null || true)" ] || return 0
        quick_path "$now"
      }

      # ── Publishing only (steps v3; see above) ──
      # An email the alerts got sent that no session has published since
      # (<state>/sent-unpublished, see run_alerts): the store must get the
      # alert state. A session's own emails are in what it publishes.
      email_new() {
        v3 || return 1
        [ -s "$state/sent-unpublished" ]
      }
      # After a v3 session that finished: the emails listed before it
      # started are published; those its run's time added stay listed.
      emails_published() {
        local left
        left=$(comm -23 <(sort -u "$state/sent-unpublished" 2>/dev/null || true) \
          <(sort -u "$state/sent-at-start" 2>/dev/null || true))
        printf '%s\n' "$left" | sed '/^$/d' >"$state/sent-unpublished.tmp"
        mv "$state/sent-unpublished.tmp" "$state/sent-unpublished"
        rm -f "$state/sent-at-start"
      }
      # Playing: a WoW Forever client is running (as wow-tsm-sync checks), or
      # a game save in the last two hours.
      playing() {
        local n
        pgrep -f '_forever_.Wow\.exe' >/dev/null && return 0
        n=$(svs | xargs -r -d '\n' stat -c %Y 2>/dev/null | sort -n | tail -1) || true
        [ -n "$n" ] && [ $(($(date +%s) - n)) -lt 7200 ]
      }
      # wait_until EPOCH WHY: wait, running the alerts on each new collection.
      wait_until() {
        if [ "$(date +%s)" -lt "$1" ]; then
          echo "publish: $2; waiting until $(date -d "@$1" '+%T')"
          while [ "$(date +%s)" -lt "$1" ]; do
            maybe_alerts
            sleep 2
          done
        fi
        echo "publish: $2"
      }
      # gate MARK: whether a session starts now (R1-R4), waiting for the
      # 10 minutes after a save; fails when the publish is deferred.
      repass=""
      gate() {
        local now last pub
        now=$(date +%s)
        last=$(stat -c %Y "$state/session-started" 2>/dev/null || echo 0)
        pub=$(stat -c %Y "$state/published" 2>/dev/null || echo 0)
        if [ "$force" = 1 ]; then echo "publish: --force"; return 0; fi
        if [ "$repass" = retry ]; then echo "publish: again, after a refused write"; return 0; fi
        if email_new; then echo "publish: an email was sent"; return 0; fi
        if [ "$(sv_lines <<<"$1")" != "$(sv_lines <"$hashes" 2>/dev/null)" ]; then
          wait_until $((last + 600)) "a game save (one session every 10 minutes at most)"
          return 0
        fi
        if playing && [ $((now - last)) -ge 1800 ]; then
          echo "publish: new data while you play"
          return 0
        fi
        if [ $((now - pub)) -ge 10800 ]; then
          echo "publish: new data, and nothing published for 3 hours"
          return 0
        fi
        if playing; then
          echo "publish deferred: new data, but a session started $(((now - last) / 60)) minutes ago (every 30 minutes at most while you play)"
        else
          echo "publish deferred: new data, last published $(((now - pub) / 60)) minutes ago (every 3 hours when you are not playing)"
        fi
        return 1
      }

      # wow-view serves a copy of main's Deals page and server, taken at
      # its start; when the worktree (now main) has other files, restart
      # it, and the open pages reload themselves (they watch the page's
      # revision), so no page needs a manual refresh after a merge.
      view_follow_main() {
        local own="$HOME/.local/state/wow-view/serve" f diff=0
        [ -d "$own" ] && [ -d "$wt/forever/t52p/serve" ] || return 0
        cmp -s "$wt/forever/t52p/dash/index.html" "$own/deals-index.html" || diff=1
        for f in "$wt"/forever/t52p/serve/*; do
          [ -f "$f" ] || continue
          cmp -s "$f" "$own/$(basename "$f")" || diff=1
        done
        if [ "$diff" = 1 ]; then
          echo "wow-view: main's pages changed; restarting it"
          systemctl --user try-restart wow-view.service || true
        fi
      }

      # Desk is the record: the worktree follows main first, so the
      # exports and tables run main's code (otherwise it stays at the
      # main of the last Claude session's pass).
      if grep -qE '"master": *"desk"' "$store/master.json" 2>/dev/null; then
        prepare_worktree || true
        view_follow_main
        # Nothing new since the last alerts run that exited 0 (see "Desk is the
        # record" above): a TSM rewrite with the same download, a retry's
        # stamp, a login.
        if [ "$force" = 0 ] && alerts_on && [ "$(desk_inputs)" = "$(cat "$state/desk-inputs" 2>/dev/null || true)" ]; then
          echo "desk is the record: no input changed since the last alerts run; nothing to do"
          exit 0
        fi
      fi
      # Every trigger: the alerts first, Claude or not; or, for a store not
      # seeded yet, the alerts run that seeds it from the session cache.
      if alerts_on || seedable; then run_alerts || true; fi
      # Desk is the record (wow-plan README "Desk is the record"): the
      # local store's master.json says so, the alerts above made the
      # exports, the tables and the emails, and no Claude session runs.
      if grep -qE '"master": *"desk"' "$store/master.json" 2>/dev/null; then
        echo "desk is the record: the alerts ran; no Claude session"
        exit 0
      fi
      if unchanged "$(current_hashes)" && ! email_new; then
        echo "no source changed since the last refresh"
        exit 0
      fi
      for pass in 1 2 3; do
        rm -f "$state/retry"
        prepare_worktree
        # A main that gained the alerts since the worktree was last reset.
        if [ "$alerts_ran" = 0 ] && { alerts_on || seedable; }; then run_alerts || true; fi
        maybe_fast
        settle
        maybe_fast
        mark=$(current_hashes)
        if [ "$pass" = 1 ] && unchanged "$mark" && ! email_new; then
          echo "no source changed since the last refresh"
          exit 0
        fi
        # Claude's usage limit: the worktree reset, the alerts and the fast
        # path above still ran; no session, and the sources stay due.
        if blocked; then
          echo "Claude is blocked until $(date -d "@$(cat "$blocked_file")" '+%F %T %Z'); no session, the sources stay due"
          exit 0
        fi
        if v3; then
          gate "$mark" || exit 0
        else
          maybe_quick
        fi
        echo "pass $pass: newest source $(date -d "@$(newest)" '+%F %T')"
        started=$(date +%s.%N)
        if ! run_session; then
          # The sources stay due: their hashes are recorded only after a
          # session that finished.
          if blocked; then exit 0; fi
          echo "the session did not finish; the next trigger tries again"
          exit 0
        fi
        printf '%s\n' "$mark" >"$hashes.tmp"
        mv "$hashes.tmp" "$hashes"
        touch -d "@$started" "$state/published"
        if v3; then emails_published; fi
        force=0 repass=""
        if [ -e "$state/retry" ]; then
          rm -f "$state/retry"
          repass=retry
          echo "the run asked to go again (a refused write); going again with fresh reads"
        elif v3; then
          # One repass at most, and only for a save or an email.
          if [ "$pass" -ge 2 ]; then exit 0; fi
          if [ "$(current_hashes | sv_lines)" != "$(sv_lines <<<"$mark")" ]; then
            repass=save
            echo "a game save during the run; going again"
          elif email_new; then
            repass=email
            echo "an email was sent during the run; going again"
          else
            exit 0
          fi
        elif unchanged "$(current_hashes)"; then
          exit 0
        else
          echo "a source changed during the run; going again"
        fi
      done
      # Three passes used: a snapshot that landed during the last one still
      # gets the fast path now; the rest waits for the next trigger.
      maybe_fast
      echo "three passes run; the next trigger refreshes the rest"
    '';
  };

  # The snapshot watcher (see Sources above): wow-plan's snapshot_watch.py,
  # copied from origin/main into its own state directory and run from there.
  snapshotWatch = pkgs.writeShellApplication {
    name = "wow-desk-refresh-snapshot";
    # tzdata: the loop runs desk_collect.py health (Los Angeles days).
    runtimeInputs = [ pkgs.coreutils pkgs.git (pkgs.python3.withPackages (ps: [ ps.tzdata ])) ];
    text = ''
      own=${lib.escapeShellArg snapshotState}
      mkdir -p "$own"
      git -C ${repo} fetch --quiet origin main || echo "fetch failed; using the last fetched main"
      src="$own/snapshot_watch.py"
      if git -C ${repo} show origin/main:forever/t52p/snapshot_watch.py >"$src.new" 2>/dev/null; then
        mv -f "$src.new" "$src"
      else
        rm -f "$src.new"
        echo "forever/t52p/snapshot_watch.py is not on wow-plan's main yet; trying again in 10 minutes"
        sleep 600
        exit 1
      fi
      exec python3 -I "$src" --state-dir ${lib.escapeShellArg stateDir}
    '';
  };

  discover = pkgs.writeShellApplication {
    name = "wow-desk-refresh-accounts";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      watch() { systemctl --user start "$1" && echo "watching $1"; }
      for dir in "${accounts}"/*/; do
        acct=$(basename "$dir")
        # WTF/Account/SavedVariables is the account-wide one, not an account.
        [ "$acct" != SavedVariables ] || continue
        watch "wow-desk-refresh-sv@$(systemd-escape "$acct").path"
        # A new realm directory in the account: this service again.
        watch "wow-desk-refresh-acct@$(systemd-escape "$acct").path"
        # The stock fast path (see above) on the same file.
        watch "wow-desk-stock-fast@$(systemd-escape "$acct").path"
        # The price history's archive of the account's ForeverPlanLog.lua
        # (tsm-history.nix); not fatal where that module is absent.
        watch "fpl-history@$(systemd-escape "$acct").path" || true
        # Each character's folder (<realm>/<character>), with or without
        # SavedVariables yet (a path unit on a missing file waits for it):
        # its GearQuestForever.lua. The names are found here, never written
        # into the config.
        for rdir in "$dir"*/; do
          [ -d "$rdir" ] || continue
          realm=$(basename "$rdir")
          [ "$realm" != SavedVariables ] || continue
          # A new character directory in the realm: this service again.
          watch "wow-desk-refresh-realm@$(systemd-escape "$acct/$realm").path"
          for cdir in "$rdir"*/; do
            [ -d "$cdir" ] || continue
            watch "wow-desk-refresh-gq@$(systemd-escape "$acct/$realm/$(basename "$cdir")").path"
          done
        done
      done
    '';
  };
  # The shared window (see "The shared window" above): wow-plan's
  # prefs_sync.py, copied from origin/main into its own state directory and
  # run from there, like the snapshot watcher.
  prefsLua = pkgs.writeShellApplication {
    name = "wow-prefs-lua";
    runtimeInputs = [ pkgs.coreutils pkgs.git pkgs.python3 ];
    text = ''
      own=${lib.escapeShellArg prefsState}
      mkdir -p "$own"
      src="$own/prefs_sync.py"
      if git -C ${repo} show origin/main:forever/t52p/prefs_sync.py >"$src.new" 2>/dev/null; then
        mv -f "$src.new" "$src"
      else
        rm -f "$src.new"
        echo "forever/t52p/prefs_sync.py is not on wow-plan's main yet"
        exit 0
      fi
      exec python3 -I "$src" lua --record ${lib.escapeShellArg prefsRecord} --out ${lib.escapeShellArg prefsOut}
    '';
  };
  # The stock fast path (see above): `desk_refresh.py stock-fast` from the
  # refresh's worktree, as the alerts run it, again while a save landed
  # during the run (three runs at most).
  stockFast = pkgs.writeShellApplication {
    name = "wow-desk-stock-fast";
    runtimeInputs = [ pkgs.coreutils pkgs.findutils pkgs.gnugrep ];
    text = ''
      wt=${lib.escapeShellArg worktree}
      if ! grep -qF 'sub.add_parser("stock-fast")' "$wt/forever/t52p/desk_refresh.py" 2>/dev/null; then
        echo "the desk refresh's worktree has no stock fast path yet; the full refresh puts the holdings in"
        exit 0
      fi
      newest() {
        find ${lib.escapeShellArg accounts} -mindepth 3 -maxdepth 3 -path '*/SavedVariables/ForeverPlanLog.lua' \
          -printf '%T@\n' 2>/dev/null | sort -n | tail -1
      }
      for pass in 1 2 3; do
        before=$(newest)
        (cd "$wt" && python3 -I forever/t52p/desk_refresh.py stock-fast) || echo "stock-fast exited $?; the full refresh puts the holdings in"
        [ "$(newest)" != "$before" ] || exit 0
        [ "$pass" = 3 ] || echo "a save landed during the run; again"
      done
    '';
  };
  # wow-desk-login (see "No timers" above): each desk service once at login,
  # so a boot catches up on what it missed. Each start on its own: a unit
  # another module did not define is skipped.
  login = pkgs.writeShellApplication {
    name = "wow-desk-login";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      for u in wow-desk-collect-snapshot.service wow-sales-rp.service wow-desk-refresh.service wow-tsm-sync.service; do
        systemctl --user start --no-block "$u" && echo "started $u" || echo "could not start $u"
      done
    '';
  };
in
{
  # nodejs: wow-plan's holds_desk.py runs the tracker's engine under node on
  # every refresh (the Market Batch holds, computed on desk); in the profile so
  # both the claude daemon's sessions and the service find it on PATH, and a
  # garbage collection cannot remove it.
  home.packages = [ refresh snapshotWatch pkgs.nodejs ];

  systemd.user.services.wow-desk-refresh = {
    Unit = {
      Description = "WoW Forever desk refresh (headless Claude Code session)";
      Wants = [ "claude-daemon.service" "wow-desk-refresh-accounts.service" ];
      After = [ "claude-daemon.service" ];
      RequiresMountsFor = [ "/srv/games" "/srv/git" ];
      # A rebuild neither restarts nor waits on a running pass (2026-12-20:
      # home-manager's switch blocked on it, and the system switch with it).
      # The path units start the next pass on the new unit.
      "X-SwitchMethod" = "keep-old";
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${refresh}/bin/wow-desk-refresh${lib.optionalString (!fastPath) " --no-fast"}${lib.optionalString (!quickPath) " --no-quick"}";
      Environment = [ "PATH=${path}" ];
      StateDirectory = "wow-desk-refresh";
      NoNewPrivileges = true;
      # At worst three passes of two fast paths (each a short analysis, the
      # 2.5-minute wait for the spool and a 10-minute session), a 15-minute
      # settle, a quick table (a short analysis and a 5-minute session) and a
      # 30-minute session, then one more fast path: about 260 minutes.
      TimeoutStartSec = "270min";
      # If memory runs out, the kernel picks this service's processes before
      # a game client or the browser (../memory.nix). A killed pass costs
      # nothing: the next one starts from the path units and redoes the work.
      OOMScoreAdjust = 800;
    };
  };

  systemd.user.services.wow-desk-login = {
    Unit = {
      Description = "Start the WoW desk services once at login (they have no timers)";
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${login}/bin/wow-desk-login";
      NoNewPrivileges = true;
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.paths.wow-desk-refresh-tsm = {
    Unit.Description = "Watch TSM's AppData.lua for the desk refresh";
    Path = {
      PathChanged = appData;
      Unit = "wow-desk-refresh.service";
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.services.wow-desk-refresh-snapshot = {
    Unit = {
      Description = "Watch for a new Battle.net auction snapshot for the desk refresh";
      RequiresMountsFor = [ "/srv/git" ];
    };
    Service = {
      Type = "simple";
      ExecStart = "${snapshotWatch}/bin/wow-desk-refresh-snapshot";
      NoNewPrivileges = true;
      Restart = "always";
      RestartSec = "30s";
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.paths.wow-desk-refresh-snapshot = {
    Unit.Description = "Watch the snapshot stamp for the desk refresh";
    Path = {
      PathChanged = "${stateDir}/snapshot";
      Unit = "wow-desk-refresh.service";
    };
    Install.WantedBy = [ "default.target" ];
  };

  # A new collection in desk's local store (wow-desk-collect.nix): the
  # alerts run on it, Claude or not.
  systemd.user.paths.wow-desk-refresh-collected = {
    Unit.Description = "Watch desk's local store for a new collection, for the desk refresh's alerts";
    Path = {
      PathChanged = "${store}/collected";
      Unit = "wow-desk-refresh.service";
    };
    Install.WantedBy = [ "default.target" ];
  };

  # New sales counts (wow-sales-rp.nix, right after each snapshot): the
  # sales-based figures (the 7-day bands and averages, the expected sales)
  # are rewritten at once, not at the next trigger. One that lands while a
  # refresh runs gets the alerts before it exits (alerts_due).
  systemd.user.paths.wow-desk-refresh-sales = {
    Unit.Description = "Watch wow-sales-rp's daily counts for the desk refresh's alerts";
    Path = {
      PathChanged = salesDays;
      Unit = "wow-desk-refresh.service";
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.services.wow-prefs-lua = {
    Unit = {
      Description = "Write the shared window from desk's local store into the game's Prefs.lua";
      RequiresMountsFor = [ "/srv/games" "/srv/git" ];
      "X-SwitchMethod" = "keep-old"; # path-triggered: see wow-desk-refresh
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${prefsLua}/bin/wow-prefs-lua";
      NoNewPrivileges = true;
    };
  };

  systemd.user.paths.wow-prefs-lua = {
    Unit.Description = "Watch the shared window in desk's local store";
    Path = {
      PathChanged = prefsRecord;
      Unit = "wow-prefs-lua.service";
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.paths."wow-desk-refresh-sv@" = {
    Unit.Description = "Watch WoW account %I's ForeverPlanLog.lua for the desk refresh";
    Path = {
      PathChanged = "${accounts}/%I/SavedVariables/ForeverPlanLog.lua";
      Unit = "wow-desk-refresh.service";
    };
  };

  # The stock fast path (see above): one instance per account, started by
  # wow-desk-refresh-accounts.
  systemd.user.services.wow-desk-stock-fast = {
    Unit = {
      Description = "Put a WoW game save's holdings into the Forever AH addon's data (desk's stock fast path)";
      RequiresMountsFor = [ "/srv/games" "/srv/git" ];
      "X-SwitchMethod" = "keep-old"; # path-triggered: see wow-desk-refresh
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${stockFast}/bin/wow-desk-stock-fast";
      Environment = [ "PATH=${path}" ];
      StateDirectory = "wow-desk-refresh";
      NoNewPrivileges = true;
      # Three runs of a pruned read and two lock waits of at most 120 s.
      TimeoutStartSec = "20min";
    };
  };

  systemd.user.paths."wow-desk-stock-fast@" = {
    Unit.Description = "Watch WoW account %I's ForeverPlanLog.lua for desk's stock fast path";
    Path = {
      PathChanged = "${accounts}/%I/SavedVariables/ForeverPlanLog.lua";
      Unit = "wow-desk-stock-fast.service";
    };
  };

  systemd.user.paths."wow-desk-refresh-gq@" = {
    Unit.Description = "Watch WoW character %I's GearQuestForever.lua for the desk refresh";
    Path = {
      PathChanged = "${accounts}/%I/SavedVariables/GearQuestForever.lua";
      Unit = "wow-desk-refresh.service";
    };
  };

  # A new realm (in an account directory) or a new character (in a realm
  # directory): wow-desk-refresh-accounts again, which watches it. Writes of
  # the account's own files (its caches on a logout) fire it too; it only
  # starts units already started, so that costs nothing.
  systemd.user.paths."wow-desk-refresh-acct@" = {
    Unit.Description = "Watch WoW account %I's directory for a new realm";
    Path = {
      PathChanged = "${accounts}/%I";
      Unit = "wow-desk-refresh-accounts.service";
    };
  };
  systemd.user.paths."wow-desk-refresh-realm@" = {
    Unit.Description = "Watch WoW realm directory %I for a new character";
    Path = {
      PathChanged = "${accounts}/%I";
      Unit = "wow-desk-refresh-accounts.service";
    };
  };

  systemd.user.services.wow-desk-refresh-accounts = {
    Unit = {
      Description = "Watch every WoW Forever account's ForeverPlanLog.lua and each character's GearQuestForever.lua";
      RequiresMountsFor = [ "/srv/games" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${discover}/bin/wow-desk-refresh-accounts";
      Environment = [ "PATH=${path}" ];
      NoNewPrivileges = true;
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.paths.wow-desk-refresh-accounts = {
    Unit.Description = "Watch WoW Forever's account list for a new account";
    Path.PathChanged = accounts;
    Install.WantedBy = [ "default.target" ];
  };
}

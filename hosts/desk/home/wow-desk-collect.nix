# wow-desk-collect: the WoW Forever auction collection on desk, with no Claude
# session. It runs the private wow-plan repo's forever/t52p/desk_collect.py
# (/srv/git/wow-plan, README.md "Collection on desk"), taken from origin/main,
# which keeps the data in local state directories; a later desk refresh
# session publishes it. What it collects, and every number, stays in those
# directories and the private repo's own store; this module only decides when
# it runs.
#
# ── Three services ────────────────────────────────────────────────────────────
#
# Nothing here runs on a clock: every run follows an event.
#
# - wow-desk-collect-snapshot: archives each new hourly Battle.net auction
#   snapshot and folds it into the local store (`desk_collect.py snapshot`).
#   Started by the snapshot watcher's stamp (wow-desk-refresh.nix, Sources),
#   which polls every house desk collects, and once at login
#   (wow-desk-login, wow-desk-refresh.nix); a snapshot already archived does
#   nothing. A stamp rewritten while it runs (systemd folds that start into
#   the running one) gets one more run before it exits; a collection left
#   behind (a failed house, a missed start) gets the stamp rewritten by the
#   watcher, which starts it again.
# - wow-desk-collect-ahl: the AHledger prices, a sanity check and a fallback
#   only (`desk_collect.py ahl`: the watched items and the items your own
#   data is sparse on). Chained to the snapshot event: when the last AHledger
#   run is over 6 hours old, the snapshot run rewrites <store>/ahl-due, which
#   wow-desk-collect-ahl.path watches. (A main whose desk_collect.py does not
#   write ahl-due yet: the snapshot run starts it itself when
#   ~/.local/state/wow-ahl/last_run.txt is over 6 hours old.) Its batches stay
#   local (applied as derived, never published) until the file
#   <store>/ahl-publish exists; then it runs `desk_collect.py ahl --publish`,
#   which journals them for the next publish session.
# - wow-desk-collect-health (`desk_collect.py health`): run by the snapshot
#   watcher's loop (wow-plan snapshot_watch.py) when its last check is over an
#   hour old, from this module's copy of the tools; the service runs it by
#   hand. When collection or publishing has been stuck for hours, it writes
#   one plain email into the desk refresh's mail spool (../wow-mail-spool.nix),
#   which root sends to the one address the spool allows. The email carries no
#   prices; the recipient is read from the desk refresh's recipient file, never
#   from this repo.
#
# ── Once by hand ──────────────────────────────────────────────────────────────
#
# Nothing: the Battle.net API client is read from ~/.config/blizzard/credentials,
# the file the desk refresh already uses. Until the scripts are on wow-plan's
# main, each run says so and stops.
#
# ── Safety ────────────────────────────────────────────────────────────────────
#
# - Read-only towards the game and the repo: the scripts are copied out of
#   origin/main (git show) into ~/.local/state/wow-desk-collect/tools and run
#   from there; the checkout is never touched. The fetch is git's only network
#   use.
# - It writes only under ~/.local/state (wow-desk-collect, wow-bnet, wow-ahl,
#   wow-store) and, for the health email, the mail spool. It never starts a
#   Claude session.
# - One run of each service at a time (flock).
#
# Logs: `journalctl --user -u 'wow-desk-collect-*'`; `wow-desk-collect
# snapshot|ahl|health` runs one by hand.

{ config, pkgs, lib, ... }:

let
  repo = "/srv/git/wow-plan";
  state = "${config.home.homeDirectory}/.local/state";
  stateDir = "${state}/wow-desk-collect";
  store = "${state}/wow-store";
  refreshState = "${state}/wow-desk-refresh";
  python = pkgs.python3.withPackages (ps: [ ps.tzdata ]);
  # What desk_collect.py runs; every one must be on main.
  tools = [ "desk_collect" "bnet_collect" "store_mirror" "merge_history" "ahl_collect" ];

  collect = pkgs.writeShellApplication {
    name = "wow-desk-collect";
    runtimeInputs = [ pkgs.coreutils pkgs.gnugrep pkgs.util-linux pkgs.git pkgs.systemd python ];
    text = ''
      cmd=''${1:-}
      case "$cmd" in
        snapshot | ahl | health) ;;
        *) echo "usage: wow-desk-collect snapshot|ahl|health" >&2; exit 2 ;;
      esac
      # The WOW_DESK_COLLECT_* overrides are for the flake check, which runs
      # this script on a scratch repo and state.
      own=''${WOW_DESK_COLLECT_STATE:-${lib.escapeShellArg stateDir}}
      repo=''${WOW_DESK_COLLECT_REPO:-${lib.escapeShellArg repo}}
      store=''${WOW_DESK_COLLECT_STORE:-${lib.escapeShellArg store}}
      bnet=''${WOW_DESK_COLLECT_BNET:-${lib.escapeShellArg "${state}/wow-bnet"}}
      ahl=''${WOW_DESK_COLLECT_AHL:-${lib.escapeShellArg "${state}/wow-ahl"}}
      refresh=''${WOW_DESK_COLLECT_REFRESH:-${lib.escapeShellArg refreshState}}
      t="$own/tools"
      mkdir -p "$t" "$store"

      exec 9>"''${XDG_RUNTIME_DIR:-/tmp}/wow-desk-collect-$cmd.lock"
      if ! flock -n 9; then
        echo "wow-desk-collect $cmd is already running; this run is covered by it"
        exit 0
      fi

      # The scripts, from origin/main, all or none; the copy under a lock of
      # its own, as the three services share the tools directory.
      git -C "$repo" fetch --quiet origin main || echo "fetch failed; using the last fetched main"
      exec 8>"$own/.tools.lock"
      flock 8
      for f in ${lib.escapeShellArgs tools}; do
        if ! git -C "$repo" cat-file -e "origin/main:forever/t52p/$f.py" 2>/dev/null; then
          echo "forever/t52p/$f.py is not on wow-plan's main yet; nothing to do"
          exit 0
        fi
      done
      for f in ${lib.escapeShellArgs tools}; do
        git -C "$repo" show "origin/main:forever/t52p/$f.py" >"$t/.$f.py.new"
        mv -f "$t/.$f.py.new" "$t/$f.py"
      done
      # The plan's watched set (forever/t52/market52.json), the base of
      # desk_collect.py's fallback before a publish has saved the page's own;
      # optional: without it the fallback is the store's watched ids alone.
      if git -C "$repo" show "origin/main:forever/t52/market52.json" >"$t/.market52.json.new" 2>/dev/null; then
        mv -f "$t/.market52.json.new" "$t/market52.json"
      else
        rm -f "$t/.market52.json.new"
      fi
      flock -u 8

      # The page's watched set, once a publish has saved it (desk_collect.py
      # falls back to the store's own docs without it).
      m52=()
      [ ! -s "$store/m52.json" ] || m52=(--m52 "$store/m52.json")

      case "$cmd" in
        snapshot)
          mkdir -p "$bnet"
          # A stamp rewritten during the run (that start was folded into
          # this one): once more, at most three runs.
          rc=0
          for _ in 1 2 3; do
            before=$(cat "$refresh/snapshot" 2>/dev/null || true)
            rc=0
            python3 -I "$t/desk_collect.py" snapshot --tools "$t" --archive-dir "$bnet" --root "$store" "''${m52[@]}" || rc=$?
            [ "$(cat "$refresh/snapshot" 2>/dev/null || true)" != "$before" ] || break
            echo "the snapshot stamp changed during the run; collecting again"
          done
          # AHledger, chained to this event: main's desk_collect.py writes
          # <store>/ahl-due itself (--ahl-every-h); an older main does not.
          if ! grep -qF -- '--ahl-every-h' "$t/desk_collect.py"; then
            last=$(stat -c %Y "$ahl/last_run.txt" 2>/dev/null || echo 0)
            if [ $(($(date +%s) - last)) -ge 21600 ]; then
              echo "AHledger last ran over 6 hours ago; starting it"
              systemctl --user start --no-block wow-desk-collect-ahl.service || true
            fi
          fi
          exit "$rc"
          ;;
        ahl)
          mkdir -p "$ahl"
          # Publishing AHledger from desk: only once you created the file.
          pub=()
          [ ! -e "$store/ahl-publish" ] || pub=(--publish)
          exec python3 -I "$t/desk_collect.py" ahl --tools "$t" --root "$store" --state "$ahl" "''${m52[@]}" "''${pub[@]}"
          ;;
        health)
          exec python3 -I "$t/desk_collect.py" health --root "$store" --spool "$refresh/mail-spool" --recipient-file "$refresh/recipient" --archive-check on
          ;;
      esac
    '';
  };

  service = cmd: description: timeout: {
    Unit = {
      Description = description;
      RequiresMountsFor = [ "/srv/git" ];
      # A rebuild neither restarts nor waits on a running collection
      # (2026-12-20, see wow-desk-refresh).
      "X-SwitchMethod" = "keep-old";
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${collect}/bin/wow-desk-collect ${cmd}";
      NoNewPrivileges = true;
      TimeoutStartSec = timeout;
      # 3: a house failed (bnet_collect archive); 4: AHledger is down. Both
      # are recorded in the store's collect_status.json, and the health
      # service emails about them when they last.
      SuccessExitStatus = "3 4";
    };
  };

in
{
  home.packages = [ collect ];

  systemd.user.services.wow-desk-collect-snapshot =
    service "snapshot" "Archive the newest Battle.net auction snapshot into desk's local store (wow-plan desk_collect.py)" "20min";
  systemd.user.services.wow-desk-collect-ahl =
    service "ahl" "Collect AHledger prices into desk's local store (wow-plan desk_collect.py)" "30min";
  # By hand only (`wow-desk-collect health`): the snapshot watcher's loop
  # runs the check hourly (see above).
  systemd.user.services.wow-desk-collect-health =
    service "health" "Email when desk's collection or publishing is stuck (wow-plan desk_collect.py)" "5min";

  # The snapshot watcher's stamp (wow-desk-refresh.nix): a new snapshot is
  # archived within seconds.
  systemd.user.paths.wow-desk-collect-snapshot = {
    Unit.Description = "Watch the snapshot stamp for desk's collection";
    Path = {
      PathChanged = "${refreshState}/snapshot";
      Unit = "wow-desk-collect-snapshot.service";
    };
    Install.WantedBy = [ "default.target" ];
  };

  # AHledger, when a snapshot run asked for it (<store>/ahl-due, see above).
  systemd.user.paths.wow-desk-collect-ahl = {
    Unit.Description = "Watch desk's local store for an AHledger run asked for by the snapshot collection";
    Path = {
      PathChanged = "${store}/ahl-due";
      Unit = "wow-desk-collect-ahl.service";
    };
    Install.WantedBy = [ "default.target" ];
  };
}

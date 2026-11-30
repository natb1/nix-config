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
# - wow-desk-collect-snapshot: archives each new hourly Battle.net auction
#   snapshot and folds it into the local store (`desk_collect.py snapshot`).
#   Started by the snapshot watcher's stamp (wow-desk-refresh.nix, Sources)
#   and by a timer at :27, :42 and :57, a few minutes after the snapshot
#   usually changes; a snapshot already archived does nothing.
# - wow-desk-collect-ahl: the AHledger prices, every 3 hours at :07
#   (`desk_collect.py ahl`).
# - wow-desk-collect-health: hourly at :17 (`desk_collect.py health`). When
#   collection or publishing has been stuck for hours, it writes one plain
#   email into the desk refresh's mail spool (../wow-mail-spool.nix), which
#   root sends to the one address the spool allows. The email carries no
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
    runtimeInputs = [ pkgs.coreutils pkgs.util-linux pkgs.git python ];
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
      flock -u 8

      # The page's watched set, once a publish has saved it (desk_collect.py
      # falls back to the store's own docs without it).
      m52=()
      [ ! -s "$store/m52.json" ] || m52=(--m52 "$store/m52.json")

      case "$cmd" in
        snapshot)
          mkdir -p "$bnet"
          exec python3 -I "$t/desk_collect.py" snapshot --tools "$t" --archive-dir "$bnet" --root "$store" "''${m52[@]}"
          ;;
        ahl)
          mkdir -p "$ahl"
          exec python3 -I "$t/desk_collect.py" ahl --tools "$t" --root "$store" --state "$ahl" "''${m52[@]}"
          ;;
        health)
          exec python3 -I "$t/desk_collect.py" health --root "$store" --spool "$refresh/mail-spool" --recipient-file "$refresh/recipient"
          ;;
      esac
    '';
  };

  service = cmd: description: timeout: {
    Unit = {
      Description = description;
      RequiresMountsFor = [ "/srv/git" ];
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

  timer = description: calendar: extra: {
    Unit.Description = description;
    Timer = { OnCalendar = calendar; } // extra;
    Install.WantedBy = [ "timers.target" ];
  };
in
{
  home.packages = [ collect ];

  systemd.user.services.wow-desk-collect-snapshot =
    service "snapshot" "Archive the newest Battle.net auction snapshot into desk's local store (wow-plan desk_collect.py)" "20min";
  systemd.user.services.wow-desk-collect-ahl =
    service "ahl" "Collect AHledger prices into desk's local store (wow-plan desk_collect.py)" "30min";
  systemd.user.services.wow-desk-collect-health =
    service "health" "Email when desk's collection or publishing is stuck (wow-plan desk_collect.py)" "5min";

  # The snapshot changes about 25 minutes past each hour; the later runs catch
  # a late one. Persistent: a boot that missed a run catches up at once.
  systemd.user.timers.wow-desk-collect-snapshot =
    timer "Archive each hourly auction snapshot" "*-*-* *:27,42,57:00" { AccuracySec = "30s"; Persistent = true; };
  systemd.user.timers.wow-desk-collect-ahl =
    timer "Collect AHledger prices every 3 hours" "*-*-* 00/3:07:00" { };
  systemd.user.timers.wow-desk-collect-health =
    timer "Check desk's collection hourly" "*-*-* *:17:00" { };

  # The snapshot watcher's stamp (wow-desk-refresh.nix): a new snapshot is
  # archived within seconds, not at the next :27, :42 or :57.
  systemd.user.paths.wow-desk-collect-snapshot = {
    Unit.Description = "Watch the snapshot stamp for desk's collection";
    Path = {
      PathChanged = "${refreshState}/snapshot";
      Unit = "wow-desk-collect-snapshot.service";
    };
    Install.WantedBy = [ "default.target" ];
  };
}

# wow-sales-rp: an hourly collector of auction-house sales for the private
# wow-plan repo (/srv/git/wow-plan, README.md "RP Horde's sales"). On each new
# hourly Battle.net auction snapshot (and once at login), it runs that repo's
# collector (forever/t52p/sales_rp.py, "collect"), taken from origin/main, which
# compares the snapshot with the previous one and keeps daily counts. What it
# measures, and every number, stays in the state directory and the private
# repo's own store; this module only decides when it runs.
#
# ── Once by hand ──────────────────────────────────────────────────────────────
#
# Nothing: the collector reads the Blizzard API client from
# ~/.config/blizzard/credentials, the file the desk refresh already uses.
# Until the collector is on wow-plan's main, each run says so and stops.
#
# ── Safety ────────────────────────────────────────────────────────────────────
#
# - Read-only towards the game and the repo: the script is copied out of
#   origin/main (git show) into the state directory and run from there; the
#   checkout is never touched. The fetch is the only network use of git.
# - It writes only under ~/.local/state/wow-sales-rp. Two Battle.net requests
#   and a token a run; a snapshot already seen does nothing.
# - One run at a time (flock). No timer: the snapshot watcher's stamp starts
#   it, a stamp rewritten during a run gets one more run before it exits,
#   and the watcher rewrites the stamp when the collection fell behind
#   (wow-desk-refresh.nix, Sources); wow-desk-login starts it at login.
#
# Logs: `journalctl --user -u wow-sales-rp`; `wow-sales-rp` runs it by hand.

{ config, pkgs, lib, ... }:

let
  repo = "/srv/git/wow-plan";
  stateDir = "${config.home.homeDirectory}/.local/state/wow-sales-rp";
  stamp = "${config.home.homeDirectory}/.local/state/wow-desk-refresh/snapshot";
  python = pkgs.python3.withPackages (ps: [ ps.tzdata ]);

  collect = pkgs.writeShellApplication {
    name = "wow-sales-rp";
    runtimeInputs = [ pkgs.coreutils pkgs.util-linux pkgs.git pkgs.gh python ];
    text = ''
      state=${lib.escapeShellArg stateDir}
      mkdir -p "$state"
      exec 9>"''${XDG_RUNTIME_DIR:-/tmp}/wow-sales-rp.lock"
      flock -n 9 || exit 0

      git -C ${repo} fetch --quiet origin main || echo "fetch failed; using the last fetched main"
      src="$state/sales_rp.py"
      if git -C ${repo} show origin/main:forever/t52p/sales_rp.py >"$src.new" 2>/dev/null; then
        mv -f "$src.new" "$src"
      else
        rm -f "$src.new"
        echo "forever/t52p/sales_rp.py is not on wow-plan's main yet; nothing to do"
        exit 0
      fi
      # The module the collector's last step imports from its own directory.
      # Without it every run saved its counts, then failed before pruning.
      mod="$state/archive_io.py"
      if git -C ${repo} show origin/main:forever/t52p/archive_io.py >"$mod.new" 2>/dev/null; then
        mv -f "$mod.new" "$mod"
      else
        rm -f "$mod.new"
      fi
      # A stamp rewritten during the run (that start was folded into this
      # one): once more, at most three runs.
      rc=0
      for _ in 1 2 3; do
        before=$(cat ${lib.escapeShellArg stamp} 2>/dev/null || true)
        rc=0
        python3 -I "$src" collect --state-dir "$state" || rc=$?
        [ "$(cat ${lib.escapeShellArg stamp} 2>/dev/null || true)" != "$before" ] || break
        echo "the snapshot stamp changed during the run; comparing again"
      done
      exit "$rc"
    '';
  };
in
{
  home.packages = [ collect ];

  systemd.user.services.wow-sales-rp = {
    Unit = {
      Description = "Compare the newest auction snapshot with the last (wow-plan sales_rp.py)";
      # A rebuild neither restarts nor waits on a running comparison
      # (2026-12-20, see wow-desk-refresh).
      "X-SwitchMethod" = "keep-old";
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${collect}/bin/wow-sales-rp";
      NoNewPrivileges = true;
      TimeoutStartSec = "10min";
      # A preferred victim if memory runs out (../memory.nix); the next
      # snapshot runs it again.
      OOMScoreAdjust = 800;
    };
  };

  # A new snapshot (the desk refresh's snapshot watcher rewrites this stamp,
  # wow-desk-refresh.nix): the sales are compared at once, so the desk
  # refresh (which watches the days directory) rewrites the sales-based
  # figures within minutes of the snapshot.
  systemd.user.paths.wow-sales-rp = {
    Unit.Description = "Watch the snapshot stamp for the sales collector";
    Path = {
      PathChanged = stamp;
      Unit = "wow-sales-rp.service";
    };
    Install.WantedBy = [ "default.target" ];
  };
}

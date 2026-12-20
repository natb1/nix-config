# wow-tsm-sync: keep one WoW account's TradeSkillMaster settings a copy of
# another's. A write of either account's TradeSkillMaster.lua (a /reload, a
# logout or the game's exit) starts it (wow-tsm-sync@<account>.path, no
# timer), as does a login (wow-desk-login, wow-desk-refresh.nix). It then
# waits until no WoW Forever client has run for a minute (checking every 15
# seconds while one runs, so a /reload mid-session is copied after the game
# exits) and, when the source or destination changed since its last look,
# copies the source's TSM settings into the destination (wow-tsm-sync.lua
# says exactly which keys). A client holds its SavedVariables in memory and
# writes them back on logout or /reload, so the copy is only made while no
# client runs: the next login on the destination account loads it.
#
# The two path units are instances of a template, started by
# wow-tsm-sync-watch (at login, and when the accounts file below changes),
# which reads the account names from that file, never from this repo.
#
# ── Once by hand ──────────────────────────────────────────────────────────────
#
# Create ~/.local/state/wow-tsm-sync/accounts, one line: the source account
# directory and the destination's, under WTF/Account, separated by a space.
# The account ids stay out of this public repo. Without the file the service
# does nothing.
#
# ── Safety ────────────────────────────────────────────────────────────────────
#
# - Only TradeSkillMaster.lua of the destination is written, through a
#   temporary file in the same directory and a rename, after the Lua reads
#   the result back equal to the merge. The destination as it was is kept in
#   the state directory (TradeSkillMaster.<account>.prev.lua, the last one).
# - Nothing is written when the two files are of different TSM builds, or
#   when the destination already holds every setting.
# - A client seen running, then or just before the rename, defers the copy.
#
# Logs: `journalctl --user -u wow-tsm-sync`. `wow-tsm-sync` runs it by hand.

{ config, pkgs, lib, ... }:

let
  accounts = "/srv/games/wow/_forever_/WTF/Account";
  stateDir = "${config.home.homeDirectory}/.local/state/wow-tsm-sync";
  merge = ./wow-tsm-sync.lua;

  sync = pkgs.writeShellApplication {
    name = "wow-tsm-sync";
    runtimeInputs = [ pkgs.coreutils pkgs.procps pkgs.util-linux pkgs.lua5_1 ];
    # The WOW_TSM_SYNC_* overrides are for the flake check.
    text = ''
      state=''${WOW_TSM_SYNC_STATE:-${lib.escapeShellArg stateDir}}
      accounts=''${WOW_TSM_SYNC_ACCOUNTS:-${lib.escapeShellArg accounts}}
      quiet=''${WOW_TSM_SYNC_QUIET:-60}
      mkdir -p "$state"
      exec 9>"''${XDG_RUNTIME_DIR:-/tmp}/wow-tsm-sync.lock"
      flock -n 9 || exit 0

      if [ ! -s "$state/accounts" ]; then
        echo "no $state/accounts (one line: source and destination account directories); nothing to do"
        exit 0
      fi
      read -r src_acct dst_acct _ <"$state/accounts" || true
      if [ -z "''${src_acct:-}" ] || [ -z "''${dst_acct:-}" ] || [ "$src_acct" = "$dst_acct" ]; then
        echo "$state/accounts must name two different accounts"
        exit 1
      fi
      src="$accounts/$src_acct/SavedVariables/TradeSkillMaster.lua"
      dst="$accounts/$dst_acct/SavedVariables/TradeSkillMaster.lua"
      for f in "$src" "$dst"; do
        [ -f "$f" ] || { echo "no $f yet (log in once on that account with TSM)"; exit 0; }
      done

      # A WoW Forever client is the wine process of _forever_'s Wow.exe.
      client() { pgrep -f '_forever_.Wow\.exe' >/dev/null; }
      # Wait until no client has run for a minute and neither file was
      # written in the last 30 seconds (a /reload mid-session: until the game
      # exits; a later write while this waits is folded into this run).
      said=0
      while :; do
        now=$(date +%s)
        if client; then
          echo "$now" >"$state/client-seen"
          [ "$said" = 1 ] || echo "a WoW Forever client is running; copying once it has exited"
          said=1
          sleep 15
          continue
        fi
        seen=$(cat "$state/client-seen" 2>/dev/null || echo 0)
        old=1
        for f in "$src" "$dst"; do
          [ $((now - $(stat -c %Y "$f"))) -ge 30 ] || old=0
        done
        if [ $((now - seen)) -ge "$quiet" ] && [ "$old" = 1 ]; then break; fi
        sleep 5
      done

      stamp=$(stat -c '%Y %s' "$src" "$dst" | tr '\n' ' ')
      [ "$stamp" != "$(cat "$state/last" 2>/dev/null || true)" ] || exit 0

      tmp="$(dirname "$dst")/.TradeSkillMaster.lua.wow-tsm-sync"
      rm -f "$tmp"
      if ! res=$(lua ${merge} "$src" "$dst" "$tmp" 2>&1); then
        rm -f "$tmp"
        printf 'not synced: %s\n' "$res"
        printf '%s\n' "$stamp" >"$state/last"
        exit 1
      fi
      if [ "$res" = unchanged ]; then
        printf '%s\n' "$stamp" >"$state/last"
        exit 0
      fi
      if client; then
        rm -f "$tmp"
        date +%s >"$state/client-seen"
        echo "a client started during the copy; trying again after it closes"
        exit 0
      fi
      cp -p "$dst" "$state/TradeSkillMaster.$dst_acct.prev.lua"
      mv -f "$tmp" "$dst"
      echo "copied the TSM settings of $src_acct to $dst_acct"
      stat -c '%Y %s' "$src" "$dst" | tr '\n' ' ' >"$state/last"
      echo >>"$state/last"
    '';
  };

  # The path units of the two accounts in the accounts file (the account
  # directory names stay out of this public repo).
  watch = pkgs.writeShellApplication {
    name = "wow-tsm-sync-watch";
    runtimeInputs = [ pkgs.coreutils pkgs.systemd ];
    text = ''
      f=${lib.escapeShellArg stateDir}/accounts
      [ -s "$f" ] || { echo "no $f; nothing to watch"; exit 0; }
      read -r src_acct dst_acct _ <"$f" || true
      for acct in ''${src_acct:-} ''${dst_acct:-}; do
        unit="wow-tsm-sync@$(systemd-escape "$acct").path"
        systemctl --user start "$unit"
        echo "watching $unit"
      done
    '';
  };
in
{
  home.packages = [ sync ];

  systemd.user.services.wow-tsm-sync = {
    Unit = {
      Description = "Copy one WoW account's TSM settings to another once no client runs";
      RequiresMountsFor = [ "/srv/games" ];
      # A rebuild neither restarts nor waits on it: it loops until the game
      # exits, and home-manager's switch blocked on it (2026-12-20).
      "X-SwitchMethod" = "keep-old";
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${sync}/bin/wow-tsm-sync";
      NoNewPrivileges = true;
      # It waits for the game to exit (see above).
      TimeoutStartSec = "infinity";
    };
  };

  # One instance per account named in the accounts file (wow-tsm-sync-watch).
  systemd.user.paths."wow-tsm-sync@" = {
    Unit.Description = "Watch WoW account %I's TradeSkillMaster.lua for the TSM settings copy";
    Path = {
      PathChanged = "${accounts}/%I/SavedVariables/TradeSkillMaster.lua";
      Unit = "wow-tsm-sync.service";
    };
  };

  systemd.user.services.wow-tsm-sync-watch = {
    Unit = {
      Description = "Watch the two accounts' TradeSkillMaster.lua named in the TSM sync's accounts file";
      RequiresMountsFor = [ "/srv/games" ];
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${watch}/bin/wow-tsm-sync-watch";
      NoNewPrivileges = true;
    };
    Install.WantedBy = [ "default.target" ];
  };

  systemd.user.paths.wow-tsm-sync-watch = {
    Unit.Description = "Watch the TSM sync's accounts file";
    Path.PathChanged = "${stateDir}/accounts";
    Install.WantedBy = [ "default.target" ];
  };
}

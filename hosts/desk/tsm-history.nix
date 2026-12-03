# A history of auction-house prices for WoW Classic Era, in
# ~/.local/state/tsm-history/history.db, from two sources (tsm-history.py):
#
# - TSM: the TSM app (gaming.nix) rewrites TradeSkillMaster_AppHelper/
#   AppData.lua on every sync and keeps no past copies; each rewrite stores
#   the data sets with a new downloadTime. Query the `price` view: dataset,
#   scope (realm or region), downloaded, item ("i:<id>"), name, field, value.
# - Auctionator: the in-game scans of the realm's own auction house, which
#   Auctionator prunes after a few weeks. Its saved variables are written on
#   logout and /reload, so they are read when WoW exits (battlenet's watcher
#   in gaming.nix) and daily. Query the `auctionator` view: realm, day,
#   item, name, low and high (the day's lowest buyout, lowest and highest
#   seen), available.
# - ForeverPlanLog (WoW Forever): the addon's own full auction scans, which
#   it keeps in a ring and drops the oldest from. Its saved variables are
#   read when WoW exits and on every write of an account's
#   ForeverPlanLog.lua (a /reload, a logout, the addon's Save scan button:
#   fpl-history@<account>.path, an instance per account, started by
#   home-manager's wow-desk-refresh-accounts, which finds the account
#   directories at run time), so every scan is kept here once; no timer. A
#   run first waits for the files to settle (no write for 10 seconds, at most
#   a minute), as one logout writes every account's file. Query the `fpl`
#   view (realm, scanned, item, name, min, units, auctions, sellers, cheap)
#   or the fpl_day table.
#
# Prices are in copper. Names are only those the TSM app has shown.

{ pkgs, ... }:

let
  wow = "/srv/games/wow";
  appData = "${wow}/_classic_era_/Interface/AddOns/TradeSkillMaster_AppHelper/AppData.lua";

  tsm-history = pkgs.writers.writePython3Bin "tsm-history" {
    libraries = [ pkgs.python3Packages.cbor2 ];
  } (builtins.readFile ./tsm-history.py);

  # Every account's: each has its own Auctionator saved variables.
  auctionator-history = pkgs.writeShellScript "auctionator-history" ''
    shopt -s nullglob
    files=("${wow}"/_classic_era_/WTF/Account/*/SavedVariables/Auctionator.lua)
    exec ${pkgs.lib.getExe tsm-history} auctionator "$STATE_DIRECTORY/history.db" "''${files[@]}"
  '';

  fpl-history = pkgs.writeShellScript "fpl-history" ''
    shopt -s nullglob
    files=("${wow}"/_forever_/WTF/Account/*/SavedVariables/ForeverPlanLog.lua)
    [ ''${#files[@]} -gt 0 ] || exit 0
    # One logout writes every account's file within seconds: wait for 10
    # quiet seconds (a minute at most), so this run reads them all.
    for _ in $(${pkgs.coreutils}/bin/seq 30); do
      newest=$(${pkgs.coreutils}/bin/stat -c %Y "''${files[@]}" | ${pkgs.coreutils}/bin/sort -n | ${pkgs.coreutils}/bin/tail -1)
      [ $(($(${pkgs.coreutils}/bin/date +%s) - newest)) -lt 10 ] || break
      ${pkgs.coreutils}/bin/sleep 2
    done
    exec ${pkgs.lib.getExe tsm-history} fpl "$STATE_DIRECTORY/history.db" "''${files[@]}"
  '';
in
{
  environment.systemPackages = [ tsm-history pkgs.sqlite ];

  systemd.user.services.tsm-history = {
    description = "Record TSM's AppData.lua into the price history";
    unitConfig = {
      RequiresMountsFor = "/srv/games";
      ConditionPathExists = appData;
    };
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "tsm-history";
      ExecStart = "${pkgs.lib.getExe tsm-history} tsm %S/tsm-history/history.db \"${appData}\" %h/.local/share/tsm-app/item_cache.json";
    };
  };

  systemd.user.services.auctionator-history = {
    description = "Record Auctionator's scans into the price history";
    unitConfig.RequiresMountsFor = "/srv/games";
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "tsm-history";
      ExecStart = auctionator-history;
    };
  };

  # Besides WoW's exit: a session that never ends cleanly, or a /reload.
  systemd.user.timers.auctionator-history = {
    description = "Record Auctionator's scans daily";
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "daily";
      Persistent = true;
    };
  };

  systemd.user.services.fpl-history = {
    description = "Record ForeverPlanLog's auction scans into the price history";
    unitConfig.RequiresMountsFor = "/srv/games";
    serviceConfig = {
      Type = "oneshot";
      StateDirectory = "tsm-history";
      ExecStart = fpl-history;
    };
  };

  # Besides WoW's exit: a /reload, a character logout or the Save scan
  # button writes the file too. One instance per account directory, started
  # by home-manager's wow-desk-refresh-accounts (the names are found at run
  # time, never written here).
  systemd.user.paths."fpl-history@" = {
    description = "Watch WoW account %I's ForeverPlanLog.lua for the price history";
    pathConfig = {
      PathChanged = "${wow}/_forever_/WTF/Account/%I/SavedVariables/ForeverPlanLog.lua";
      Unit = "fpl-history.service";
    };
  };

  systemd.user.paths.tsm-history = {
    description = "Watch TSM's AppData.lua for a new sync";
    wantedBy = [ "default.target" ];
    pathConfig.PathChanged = appData;
  };
}

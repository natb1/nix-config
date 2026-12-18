# The daily copy of the Claude sessions' store: a SQLite file on the root
# disk, under n8's home (~/.claude/principal/store/principal.db), written by
# the sessions' own tools at any time. Each day a dated copy goes to
# store/backup/ beside it, seven kept, and restic (media.nix) sends that
# folder offsite with the rest of ~/.claude/principal; restic skips the live
# file, which, read mid-write with its -wal beside it, can restore torn.
#
# Why a copy and not the live file: SQLite's online backup API reads the
# store as one more reader, so the copy is the last committed state however
# busy the writers are; restic reads bytes, and the store's main file and
# its -wal at different moments. The copy is checked (integrity_check) before
# it takes its dated name. The script (principal-store-backup-script.nix) says
# what guarantees that and what does not.
#
# Ordering: restic-backups-media wants and runs after this unit (media.nix),
# so each snapshot carries a copy made minutes before it. Wants, not
# Requires: a failed copy alerts here, and restic still runs and keeps the
# copies already made. The daily timer runs it too, on days restic does not.
#
# Before the store exists (it is made once, by hand) the unit finds no
# state.json, or one with no store_id (the plugin's registry shares the
# file), and exits 0 saying so. With a store_id and no store, it fails and
# alerts: a lost store, not a new one.
#
# Not here: a restic snapshot of store/backup/ alone at each sitting's close
# (it needs n8 to start a root unit, a privilege design of its own), and the
# offsite restore test, owed before the store carries the sessions' work.

{ pkgs, ... }:

let
  home = "/home/n8/.claude/principal";
  alert = import ./alert.nix { inherit pkgs; };
  backup = pkgs.callPackage ./principal-store-backup-script.nix { };
in
{
  systemd.services.principal-store-backup = {
    description = "Copy the sessions' store to a dated, checked backup";
    unitConfig.OnFailure = "principal-store-backup-failed.service";
    path = [ pkgs.sqlite pkgs.coreutils ];
    serviceConfig = {
      Type = "oneshot";
      # n8, not root: the store and its folder are n8's and 0700, and the
      # copy is made n8's and private (UMask) like the store itself.
      User = "n8";
      Group = "users";
      UMask = "0077";
      ExecStart = "${backup}/bin/principal-store-backup ${home}";
    };
  };

  systemd.timers.principal-store-backup = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "daily";
      Persistent = true; # catch up after downtime
      # No WakeSystem: this board's RTC has no alarm (media.nix, restic's
      # timer), and with it set the timer fails to load.
    };
  };

  # The alert, as for restic and principal-private (alert.nix): mail and a
  # pop-up. A Persistent timer can fire early in boot, before the network,
  # so the alert waits for network-online.target, as principal-private's.
  systemd.services.principal-store-backup-failed = {
    description = "Alert: principal-store-backup failed";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig.Type = "oneshot";
    script = alert {
      unit = "principal-store-backup";
      subject = "desk: the sessions' store backup failed";
      app = "principal-store-backup";
      title = "The sessions' store backup failed";
    };
  };
}

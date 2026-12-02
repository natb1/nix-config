# /srv/media/principal: an hourly copy of the working state of Claude
# sessions on desk, which lives on the root disk. On /srv/media it rides the
# daily restic snapshot to Hetzner (media.nix) with everything else there,
# with no backup of its own to keep.
#
# Not part of the library: media-stage never files into it, and its lint
# walks only the library folders. Private to n8, 0700 with no ACLs:
# media-acl leaves it out (media-group.nix), as it does Immich's folder.
#
# A copy, not a mirror of the whole tree: each source is synced into a leaf
# of its own with --delete, so a file gone from a source goes from its copy,
# but a leaf whose source is gone (a finished session's scratch) is kept.

{ pkgs, ... }:

let
  dest = "/srv/media/principal";
  alert = import ./alert.nix { inherit pkgs; };
in
{
  # 0700, not the 0770 the media-acl-mask check wants under /srv/media: that
  # is for the group's folders, and the check leaves this one out.
  systemd.tmpfiles.rules = [ "d ${dest} 0700 n8 users -" ];

  systemd.services.principal-state = {
    description = "Copy Claude sessions' working state to ${dest}";
    # The footgun of media.nix: without the bulk SSD, this would write the
    # copy into an empty /srv/media on the root disk, beside the original.
    after = [ "srv-media.mount" "systemd-tmpfiles-setup.service" ];
    requires = [ "srv-media.mount" ];
    unitConfig.OnFailure = "principal-state-failed.service";
    serviceConfig = {
      Type = "oneshot";
      User = "n8";
      Group = "users";
      # The parents mkdir makes, and LAST-BACKUP, private like the rest.
      UMask = "0077";
    };
    path = [ pkgs.rsync pkgs.coreutils ];
    script = ''
      shopt -s nullglob
      # copy SRC LEAF: SRC's contents into ${dest}/LEAF. A missing source is
      # skipped: a project with no memory yet, or a session with no scratch.
      # The modes are forced, not copied, so nothing here is readable past
      # n8 whatever the source's were; with --perms (in -a) on, which is what
      # makes --chmod reach files and folders the copy already has. Exit 24 (a file vanished mid-copy) is
      # a live session writing, and the next hour's run picks it up.
      copy() {
        [ -d "$1" ] || return 0
        mkdir -p "${dest}/$2"
        rc=0
        rsync -a --delete --chmod=D700,F600 "$1/" "${dest}/$2/" || rc=$?
        [ "$rc" -eq 0 ] || [ "$rc" -eq 24 ]
      }

      copy /home/n8/natb1/CanonDB/.work CanonDB-work
      copy /home/n8/.claude/principal claude-principal
      for m in /home/n8/.claude/projects/*/memory; do
        copy "$m" "memory/$(basename "$(dirname "$m")")"
      done
      for s in /home/n8/.claude/jobs/*/tmp/speaker; do
        copy "$s" "session-scratch/$(basename "$(dirname "$(dirname "$s")")")/speaker"
      done

      # Reached only if every copy succeeded (the script runs under set -e).
      # A new file renamed over the old, so it takes this unit's umask.
      date -u +%Y-%m-%dT%H:%M:%SZ > ${dest}/LAST-BACKUP.new
      mv ${dest}/LAST-BACKUP.new ${dest}/LAST-BACKUP
    '';
  };

  # Persistent, because desk sleeps: an hour missed while suspended runs on
  # wake. Not ordered against restic: rsync replaces each file whole, so a
  # snapshot taken mid-copy holds at worst a mix of this hour's and the
  # last, and the next day's snapshot has a clean one.
  systemd.timers.principal-state = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "hourly";
      Persistent = true;
    };
  };

  # The alert, as for restic and the scrub (alert.nix): mail and a pop-up.
  systemd.services.principal-state-failed = {
    description = "Alert: principal-state failed";
    serviceConfig.Type = "oneshot";
    script = alert {
      unit = "principal-state";
      subject = "desk: copy of Claude sessions' state failed";
      app = "principal-state";
      title = "Copy of Claude sessions' state failed";
    };
  };
}

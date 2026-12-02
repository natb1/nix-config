# /srv/media/principal: an hourly copy of the working state of Claude
# sessions on desk, which lives on the root disk. On /srv/media it rides the
# daily restic snapshot to Hetzner (media.nix) with everything else there,
# with no backup of its own to keep.
#
# Not part of the library: media-stage never files into it, and its lint
# walks only the library folders. Private to n8: media-acl leaves it out
# (media-group.nix), as it does Immich's folder, and the `media` SMB share
# hides it (media.nix). Leaving it out of media-acl is not enough on its
# own: a folder made under /srv/media inherits the media group's default
# ACL, and a default ACL overrides the umask. What keeps it private is the
# script: it strips every ACL and default ACL from the tree on each run and
# forces 0700 folders and 0600 files.
#
# A copy, not a mirror of the whole tree: each source is synced into a leaf
# of its own with --delete, so a file gone from a source goes from its copy,
# but a leaf whose source is gone (a finished session's scratch) is kept.

{ pkgs, ... }:

let
  dest = "/srv/media/principal";
  alert = import ./alert.nix { inherit pkgs; };
  restic = "restic-backups-media.service";
in
{
  # tmpfiles makes the folder, never the script (below). 0700, not the 0770
  # the media-acl-mask check wants under /srv/media: that is for the group's
  # folders, and the check leaves this one out.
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
      UMask = "0077";
      # A oneshot waits forever by default, and restic waits on this one
      # (After=, below): a hung copy would hold the backup with it. A normal
      # run takes seconds, so 15 minutes is far past any real copy; past
      # it the run is killed, fails and alerts, and restic goes ahead.
      TimeoutStartSec = "15min";
      # Kept apart from restic, which exits 3 (a failure, and an alert) when
      # a file it listed is gone by the time it reads it, as rsync's renames
      # and --delete do here: the 2026-09-26 false alarm, for staging. Two
      # halves, because systemd orders queued jobs but not a job against a
      # unit already running. While restic runs (it is "activating" for its
      # whole run, being a oneshot), this condition skips the hour: a skip,
      # not a failure, and the next hour copies. While this runs, restic
      # waits (its After=, below). No lock file: restic runs as root and
      # this as n8, and ordering needs no shared path.
      ExecCondition = pkgs.writeShellScript "principal-state-not-during-restic" ''
        state=$(${pkgs.systemd}/bin/systemctl show -P ActiveState ${restic})
        case "$state" in
          activating|active|deactivating|reloading) exit 1 ;;
        esac
      '';
    };
    path = [ pkgs.rsync pkgs.coreutils pkgs.findutils pkgs.acl ];
    # Arguments, not constants, so a run by hand can aim at a scratch copy:
    # the destination, and the home the sources are under.
    scriptArgs = "${dest} /home/n8";
    script = ''
      shopt -s nullglob
      dest=$1 home=$2

      # Never create the destination (tmpfiles does), so that a run with
      # the SSD missing or the folder gone fails here and alerts, rather
      # than making a folder that inherits the media group's ACL.
      if [ ! -d "$dest" ] || [ -L "$dest" ] \
        || [ "$(stat -c '%U %a' "$dest")" != "$(id -un) 700" ]; then
        echo "$dest: not a folder of $(id -un) with mode 0700; not copying" >&2
        exit 1
      fi
      setfacl -b -k "$dest"

      # copy SRC LEAF: SRC's contents into $dest/LEAF. A source missing or
      # empty is skipped, never mirrored as empty: a project with no memory
      # yet, a session with no scratch, or a tree wiped or re-made, whose
      # copy is then what is left. --max-delete: the largest tree is a few
      # thousand entries, so a thousand deletions in one hour is most of it,
      # more like a wipe than work; rsync stops deleting and exits 25, which
      # fails the run and alerts. It slows a wipe and raises the alarm, but
      # does not stop it: each hour deletes the next thousand, so the copy
      # catches up by itself (alerting, no LAST-BACKUP, until it has), and
      # the daily restic snapshot is the real floor. After a deliberate
      # cleanup, a run of the rsync line by hand without the limit clears it
      # at once. Exit 24 (a file vanished mid-copy) is a
      # live session writing; the next hour's run picks it up.
      copy() {
        if [ ! -d "$1" ] || [ -z "$(ls -A "$1")" ]; then
          echo "skipped, missing or empty: $1"
          return 0
        fi
        mkdir -p "$dest/$2"
        rc=0
        rsync -a --delete --max-delete=1000 --chmod=D700,F600 "$1/" "$dest/$2/" || rc=$?
        [ "$rc" -eq 0 ] || [ "$rc" -eq 24 ] || { echo "rsync exit $rc: $1" >&2; return 1; }
      }

      # One failed source does not stop the others; the run still fails.
      failed=0
      copy "$home/natb1/CanonDB/.work" CanonDB-work || failed=1
      copy "$home/.claude/principal" claude-principal || failed=1
      for m in "$home"/.claude/projects/*/memory; do
        copy "$m" "memory/$(basename "$(dirname "$m")")" || failed=1
      done
      for s in "$home"/.claude/jobs/*/tmp/speaker; do
        copy "$s" "session-scratch/$(basename "$(dirname "$(dirname "$s")")")/speaker" || failed=1
      done

      # The whole tree, whoever made each part (the parents mkdir made,
      # earlier hand copies): no ACL entry, folders 0700, files 0600. Only
      # what differs is changed: a chmod changes ctime, and restic reads
      # again every file whose ctime moved.
      setfacl -R -b -k "$dest"
      find "$dest" -type d ! -perm 700 -exec chmod 700 {} +
      find "$dest" -type f ! -perm 600 -exec chmod 600 {} +

      [ "$failed" -eq 0 ] || exit 1
      date -u +%Y-%m-%dT%H:%M:%SZ > "$dest/LAST-BACKUP.new"
      chmod 600 "$dest/LAST-BACKUP.new"
      mv "$dest/LAST-BACKUP.new" "$dest/LAST-BACKUP"
    '';
  };

  # The other half of keeping the two apart (ExecCondition, above).
  systemd.services.restic-backups-media.after = [ "principal-state.service" ];

  # Persistent, because desk sleeps: an hour missed while suspended runs on
  # wake.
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

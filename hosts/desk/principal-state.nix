# /srv/media/principal: the live working state of Claude sessions on desk.
# The sessions' tools read and write it here directly (their own config,
# outside this repo), at any time: the primary data, served from here. On
# /srv/media it rides the daily restic snapshot to Hetzner (media.nix) with
# everything else there, with no backup of its own to keep. Some of the
# sessions' state stays on the root disk, in the home folder; media.nix adds
# those paths to the same backup.
#
# Not part of the library: media-stage never files into it, and its lint
# walks only the library folders.
#
# Nothing in this repo creates the folder, at boot or on a switch: it holds
# primary data, so a missing folder is a loss to report, not to paper over
# with an empty one, and a folder made while the bulk SSD is not mounted
# would land on the root disk, outside the backup and hidden once the volume
# mounts over it. It is made once, by hand.
#
# Private to n8. What guarantees that:
#   - The folder itself: owned by n8, mode 0700, and no ACL and no default
#     ACL (checked by the oneshot below at boot). With no default ACL,
#     nothing a session creates beneath it inherits the media group's
#     default ACL from /srv/media; and with a 0700 parent, no other user
#     (root aside) can reach anything beneath it, whatever a child's own bits
#     or ACL say.
#   - media-acl prunes it (media-group.nix), so the group's ACL is never
#     put on the tree.
#   - The `media` SMB share vetoes the name (media.nix), so the share, which
#     forces user n8, never serves it.
# What does not: the bits and ACLs of anything beneath the folder. Nothing
# here sets or checks them, so a child moved in with an ACL keeps it, and is
# private only because of its parent. Nor is the folder re-checked between
# boots: a hand chmod or setfacl on it lasts until the next boot. And root,
# and so restic, reads it all.

{ pkgs, ... }:

let
  dir = "/srv/media/principal";
  mount = "/srv/media";
  alert = import ./alert.nix { inherit pkgs; };
in
{
  # At boot, a check of the folder itself, touching nothing beneath it. It
  # fails, and alerts, when:
  #   - /srv/media is not mounted, or the folder is not on that volume;
  #   - the folder is missing, is a link or not a folder, or is not n8's;
  #     then nothing is changed;
  #   - the folder's mode is not 0700, or it carries an ACL or a default ACL;
  #     then it is first set to 0700 with no ACL, and still alerts, since
  #     something put them there.
  # Never creates the folder. Not ordered on media-acl, which prunes the
  # folder and so never races this.
  systemd.services.principal-private = {
    description = "Check ${dir} is private to n8: no ACL, mode 0700";
    # After=, not Requires=: with the bulk SSD absent, a Requires= would hold
    # this back as a failed dependency, and whether that starts OnFailure is
    # not relied on here. Without it, this runs, finds /srv/media not
    # mounted, fails, logs why and alerts.
    after = [ "srv-media.mount" "local-fs.target" ];
    wantedBy = [ "multi-user.target" ];
    unitConfig.OnFailure = "principal-private-failed.service";
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # n8, not root: the folder is n8's, so n8 can do all of this, and a
      # folder of anyone else's fails here rather than being changed.
      User = "n8";
      Group = "users";
    };
    path = [ pkgs.coreutils pkgs.acl pkgs.util-linux ];
    # Arguments, not constants, so a run by hand can aim at a scratch folder:
    # the folder, and the mount it must be on.
    scriptArgs = "${dir} ${mount}";
    script = ''
      dir=$1 mount=$2
      if ! mountpoint -q "$mount"; then
        echo "$mount: not mounted" >&2
        exit 1
      fi
      if [ ! -d "$dir" ] || [ -L "$dir" ]; then
        echo "$dir: missing, or not a folder" >&2
        exit 1
      fi
      if [ "$(stat -c %d "$dir")" != "$(stat -c %d "$mount")" ]; then
        echo "$dir: not on the volume mounted at $mount" >&2
        exit 1
      fi
      if [ "$(stat -c %U "$dir")" != "$(id -un)" ]; then
        echo "$dir: owned by $(stat -c %U "$dir"), not $(id -un)" >&2
        exit 1
      fi
      bad=0
      if [ "$(stat -c %a "$dir")" != 700 ]; then
        echo "$dir: mode $(stat -c %a "$dir"), set to 700" >&2
        bad=1
      fi
      # --skip-base prints nothing unless an ACL or default ACL is there.
      if [ -n "$(getfacl --absolute-names --skip-base "$dir")" ]; then
        echo "$dir: carried an ACL, removed" >&2
        bad=1
      fi
      # -b: every ACL entry; -k: the default ACL. The folder only, not -R.
      setfacl -b -k "$dir"
      chmod 0700 "$dir"
      exit "$bad"
    '';
  };

  # The alert, as for restic and the scrub (alert.nix): mail and a pop-up.
  # Unlike theirs, the check runs early in boot, seconds before the network
  # is up, so the alert waits for network-online.target and the mail can go
  # out. On the alert, not the check, so the check itself is not delayed.
  # The pop-up stays best-effort: it needs n8's session bus and a
  # notification daemon, which at boot may not be there yet; the mail is the
  # alert that counts.
  systemd.services.principal-private-failed = {
    description = "Alert: principal-private failed";
    after = [ "network-online.target" ];
    wants = [ "network-online.target" ];
    serviceConfig.Type = "oneshot";
    script = alert {
      unit = "principal-private";
      subject = "desk: ${dir} is not as it should be";
      app = "principal-private";
      title = "${dir} is not as it should be";
    };
  };
}

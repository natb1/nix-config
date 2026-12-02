# /srv/media/principal: the live working state of Claude sessions on desk.
# The sessions' tools read and write it here directly (their own config,
# outside this repo), at any time: the primary data, served from here. On
# /srv/media it rides the daily restic snapshot to Hetzner (media.nix) with
# everything else there, with no backup of its own to keep.
#
# Not part of the library: media-stage never files into it, and its lint
# walks only the library folders.
#
# Private to n8. What guarantees that:
#   - The folder itself: owned by n8, mode 0700, and no ACL and no default
#     ACL (tmpfiles and the oneshot below). With no default ACL, nothing a
#     session creates beneath it inherits the media group's default ACL from
#     /srv/media; and with a 0700 parent, no other user (root aside) can
#     reach anything beneath it, whatever a child's own bits or ACL say.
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
  alert = import ./alert.nix { inherit pkgs; };
in
{
  # tmpfiles makes the folder and resets its owner and mode on every boot
  # and switch, but does not clear an ACL: a folder made under /srv/media
  # inherits the media group's default ACL (the oneshot below clears it).
  # 0700, not the 0770 the media-acl-mask check wants under /srv/media: that
  # is for the group's folders, and the check leaves this one out.
  systemd.tmpfiles.rules = [ "d ${dir} 0700 n8 users -" ];

  # At boot: the folder itself left with no ACL, no default ACL and mode
  # 0700. It refuses nothing and touches nothing beneath the folder. Not
  # ordered on media-acl, which prunes the folder and so never races this.
  # Fails, and alerts, if the folder is missing or is not n8's.
  systemd.services.principal-private = {
    description = "Keep ${dir} private to n8: no ACL, mode 0700";
    # The footgun of media.nix: without the bulk SSD, this would check an
    # empty /srv/media on the root disk.
    after = [ "srv-media.mount" "systemd-tmpfiles-setup.service" ];
    requires = [ "srv-media.mount" ];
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
    path = [ pkgs.coreutils pkgs.acl ];
    # An argument, not a constant, so a run by hand can aim at a scratch
    # folder.
    scriptArgs = dir;
    script = ''
      dir=$1
      if [ ! -d "$dir" ] || [ -L "$dir" ] \
        || [ "$(stat -c %U "$dir")" != "$(id -un)" ]; then
        echo "$dir: not a folder of $(id -un)" >&2
        exit 1
      fi
      # -b: every ACL entry; -k: the default ACL. The folder only, not -R.
      setfacl -b -k "$dir"
      chmod 0700 "$dir"
    '';
  };

  # The alert, as for restic and the scrub (alert.nix): mail and a pop-up.
  systemd.services.principal-private-failed = {
    description = "Alert: principal-private failed";
    serviceConfig.Type = "oneshot";
    script = alert {
      unit = "principal-private";
      subject = "desk: ${dir} is missing or not n8's";
      app = "principal-private";
      title = "${dir} is missing or not n8's";
    };
  };
}

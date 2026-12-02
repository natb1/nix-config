# The `media` group: everyone who searches, downloads and files media on
# desk runs the same tools as themselves, on the same state. Today n8 and
# drlindsey (hosts/desk/drlindsey.nix).
#
# What the group shares, read-write:
#   /srv/media            staging and the library (hosts/desk/media.nix)
#   /var/lib/media-fetch  media-fetch's results and jobs, which its pump
#                         service (hosts/desk/soulseek.nix) serves
#   /var/lib/beets        beets' library database and import log
#                         (hosts/desk/home/media-tools.nix)
# and, read-only, the API keys media-fetch uses: slskd's (/etc/slskd/api.env)
# and itch.io's (/etc/itch/api.env, written by hand: README.md), and the one
# media-stage asks Kavita to scan with (/etc/kavita/api-key, by hand too:
# hosts/desk/kavita.nix), each 0440 n8:media. And the Navidrome account
# media-playlist manages playlists with (/etc/navidrome/login.env, by hand:
# hosts/desk/music.nix), the same mode.
#
# Owners stay what they were — each file is its creator's — and POSIX ACLs
# give the group the rest: `g:media:rwX` on what is there, and a default ACL
# (`d:g:media:rwX`) that every new file and folder inherits, whoever makes
# it and whatever their umask. So the library's "files enter only through
# media-stage" rule is the skill's and media-stage's locks, as it already was
# for n8 on desk; the Mac still sees the library read-only over SMB.
#
# Keeping the ACLs: on a file with an ACL the group mode bits are its mask,
# so anything that sets a mode narrows the group's access. The tools that
# rewrite a file (media-stage's tagging, SQLite's journal) copy the old
# file's mode, mask included, so they keep it; the tmpfiles modes here and in
# media.nix, soulseek.nix and the library folders' modules (jellyfin.nix,
# kavita.nix, music.nix) are 0775 / 0770 so a boot or a switch doesn't take
# write away (a flake check, media-acl-mask, holds /srv/media to that).
# What does narrow it — rsync -a of a 0644 source, say — the service below
# fixes at the next boot (or `systemctl restart media-acl`); until then the
# group can still read the file, and move it, which needs only the folder.
#
# Two exceptions: /srv/media/immich, the phones' photos, which only Immich
# writes (hosts/desk/immich.nix). media-acl leaves it out, and Immich strips
# what it inherited. And /srv/media/principal, n8's private copy of Claude
# sessions' working state (hosts/desk/principal-state.nix), not media.

{ pkgs, ... }:

let
  shared = [ "/srv/media" "/var/lib/media-fetch" "/var/lib/beets" ];
in
{
  users.groups.media = { };
  users.users.n8.extraGroups = [ "media" ];

  systemd.tmpfiles.rules = [
    "d /var/lib/media-fetch 0770 n8 media -"
    "d /var/lib/beets 0770 n8 media -"
    "d /etc/itch 0755 root root -"
    "z /etc/itch/api.env 0440 n8 media -"
    # media-fetch's itch.io downloads, before delivery into a batch; a dot
    # directory, so no batch can be named for it.
    "d /srv/media/staging/.itch 0775 n8 users -"
  ];

  # Once: before these were shared they were n8's, in n8's home. Copied only
  # into an empty new directory, and the old one renamed, not deleted, so a
  # rerun does nothing and nothing is lost.
  systemd.services.media-state-move = {
    description = "Move media-fetch's and beets' state out of n8's home";
    after = [ "systemd-tmpfiles-setup.service" ];
    before = [ "media-acl.service" "media-fetch.service" ];
    requiredBy = [ "media-acl.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    path = [ pkgs.coreutils ];
    script = ''
      move() {  # move OLD NEW FILE...: FILEs of OLD into NEW, if NEW is empty
        old=$1 new=$2; shift 2
        [ -d "$old" ] && [ -z "$(ls -A "$new")" ] || return 0
        for f in "$@"; do
          if [ -e "$old/$f" ]; then cp -a "$old/$f" "$new/"; fi
        done
        mv "$old" "$old.moved-to-$(basename "$new")"
        echo "moved $old to $new"
      }
      move /home/n8/.local/state/media-fetch /var/lib/media-fetch results jobs
      move /home/n8/.local/share/beets /var/lib/beets library.db import.log
    '';
  };

  systemd.services.media-acl = {
    description = "Give the media group read-write access to the media state";
    after = [ "srv-media.mount" "systemd-tmpfiles-setup.service" ];
    requires = [ "srv-media.mount" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    # A default ACL is for folders only (setfacl -R skipped files quietly; one
    # at a time, setfacl fails on them), and links are left alone, as -R did.
    # principal: n8's alone, and its own script strips any ACL from it
    # (principal-state.nix); the group has no business there.
    script = ''
      ${pkgs.findutils}/bin/find ${toString shared} \
        \( -path /srv/media/immich -o -path /srv/media/principal \) -prune \
        -o -type d -exec ${pkgs.acl}/bin/setfacl -m g:media:rwX,d:g:media:rwX {} + \
        -o ! -type l -exec ${pkgs.acl}/bin/setfacl -m g:media:rwX {} +
    '';
  };
}

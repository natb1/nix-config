# /srv/media as an SMB share — Media storage Step 1.
# docs/desktop-migration.md, "Media storage", is the design. Step 2 (restic
# to Hetzner) is below; Step 3 (bringing the media in) is by hand.
#
# SMB, not NFS: the clients are the MacBook and Windows, and SMB is the one
# protocol both speak well.
#
# Tailnet-only, plus the Windows guest over virbr0 — decided 2026-09-24. The
# Mac already reaches desk over a *direct* tailnet path (tailscale ping shows
# no relay), so the LAN would add no speed, only a second way in: port 445 on
# Wi-Fi, where `hosts allow` also turned out to let IPv6 through. What that
# gives up is Finder's sidebar discovery (mDNS is LAN-only; use
# smb://desk/media) and access from bare-metal Windows unless it runs
# Tailscale — install Tailscale there rather than reopening Wi-Fi.
#
# Not managed by this repo: Samba's own password database. `smbpasswd -a n8`
# is hand-provisioned, and listed in the README's unmanaged-state section.

{ pkgs, ... }:

let
  # restic's -o for the Storage Box, shared by the backup and its unlock
  # (below). BatchMode: an ssh prompt inside restic's pipe cannot be answered
  # and surfaces as an HTTP timeout; fail fast with ssh's own error instead.
  rcloneProgram = "rclone.program='ssh -p 23 -i /etc/restic/id_ed25519 -o BatchMode=yes u676942@u676942.your-storagebox.de'";

  # The alert for a failed unit (restic's and the scrub's, below): mail and a
  # pop-up. Its own file, since principal-state.nix alerts the same way.
  alert = import ./alert.nix { inherit pkgs; };
in
{
  services.samba = {
    enable = true;
    openFirewall = false; # opened per-interface below instead

    # Both default on, and this share needs neither. nmbd is NetBIOS naming,
    # which only SMB1-era clients use, and winbindd is for joining a domain.
    nmbd.enable = false;
    winbindd.enable = false;

    settings = {
      global = {
        "server string" = "desk";
        "workgroup" = "WORKGROUP";
        # Reachability is scoped by `hosts allow` plus the per-interface
        # firewall rules below — NOT by `bind interfaces only`. smbd binds the
        # interfaces that exist when it starts and never picks up later ones,
        # and tailscale0 and virbr0 both routinely appear after it: the share
        # would silently be unreachable from the tailnet and the guest until
        # the next restart.
        #
        # Loopback, libvirt's default NAT network, and the tailnet's IPv4
        # (CGNAT) and IPv6 ranges — MagicDNS can hand the Mac either.
        "hosts allow" = "127.0.0.1 ::1 192.168.122.0/24 100.64.0.0/10 fd7a:115c:a1e0::/48";
        # ALL, not 0.0.0.0/0: that matches only IPv4, and an IPv6 client that
        # matched neither list was let straight through (found 2026-09-24).
        "hosts deny" = "ALL";
        "server min protocol" = "SMB3";
        # macOS: resource forks and xattrs without littering ._ files everywhere.
        "vfs objects" = "catia fruit streams_xattr";
        "fruit:metadata" = "stream";
        "fruit:posix_rename" = "yes";
      };
      # The library is read-only over SMB; batches arrive through
      # media-staging, and media-stage moves them in, on desk. Added
      # 2026-09-25 so that nothing — Finder, a script, an agent that never
      # heard of media-stage — writes into the library past the rename table,
      # the checks and the locks (docs/desktop-migration.md, "Filing a
      # batch"). Deleting or renaming inside the library is done on desk too.
      media = {
        path = "/srv/media";
        browseable = "yes";
        "read only" = "yes";
        "valid users" = "n8";
        "force user" = "n8";
        # The share is for the library. principal/ is session state, not
        # media (hosts/desk/principal-state.nix): hidden, and refused if
        # asked for. Samba vetoes by name at any depth, not by path: an
        # artist, author, game or channel folder named Principal (any case)
        # would vanish from this share too, though not from Jellyfin,
        # Navidrome or Kavita. None is today.
        "veto files" = "/principal/";
      };
      media-staging = {
        path = "/srv/media/staging";
        browseable = "yes";
        "read only" = "no";
        "valid users" = "n8";
        "force user" = "n8";
        # Group-writable, and the media group's default ACL honoured, so what
        # the Mac stages is the group's to edit too (hosts/desk/media-group.nix).
        "inherit acls" = "yes";
        "create mask" = "0664";
        "directory mask" = "0775";
      };
    };
  };

  # disko creates the subvolume root-owned, and `force user = n8` means every
  # write through the share is n8's — so without this the share is read-only
  # in practice. `d` adjusts the owner of a directory that already exists.
  # 0775: with the media group's ACL on them, the group bits are the ACL mask
  # (hosts/desk/media-group.nix).
  systemd.tmpfiles.rules = [
    "d /srv/media 0775 n8 users -"
    "d /srv/media/staging 0775 n8 users -"
  ];

  # The procedure, where anyone listing either share sees it. Installed, not
  # symlinked (Samba will not follow a link out of the share into the store),
  # and rewritten by any switch that changes it — tmpfiles' C never replaces
  # an existing file.
  systemd.services.media-readme = {
    description = "Install README.md on the media shares";
    after = [ "srv-media.mount" "systemd-tmpfiles-setup.service" ];
    requires = [ "srv-media.mount" ];
    wantedBy = [ "multi-user.target" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
    };
    script = ''
      install -m 0444 ${./media-README.md} /srv/media/README.md
      install -m 0444 ${./media-README.md} /srv/media/staging/README.md
    '';
  };

  # WS-Discovery, so the Windows guest finds the share on virbr0. Multicast
  # discovery does not cross the tailnet, so this is for the guest only —
  # and held to virbr0: with no interface named, wsdd announces desk on every
  # one, Wi-Fi included. It follows interfaces as they come and go, so it
  # starts serving the bridge whenever libvirt creates it.
  #
  # No mDNS advertisement, deliberately: it would announce on Wi-Fi a share
  # Wi-Fi cannot reach. (If the LAN ever comes back, note that nixpkgs builds
  # samba with enableMDNS = false, so smbd's `multicast dns register` is a
  # silent no-op — it needs a static services.avahi.extraServiceFiles entry.)
  services.samba-wsdd = {
    enable = true;
    interface = "virbr0";
  };

  # tailscale0 is a trusted interface in modules/nixos/tailscale.nix, so the
  # tailnet needs no rule here. No rule for wlp14s0 either: that is what keeps
  # the share off the LAN.
  #
  # The Windows guest, NATed behind virbr0. The bridge arrives with libvirt
  # (Phase 4); a rule for an interface that does not exist yet is inert.
  networking.firewall.interfaces.virbr0 = {
    allowedTCPPorts = [ 445 5357 ];
    allowedUDPPorts = [ 3702 ];
  };

  # Bit rot on a volume nobody reads for months is the failure you find out
  # about from a restore. Make it an alert instead.
  #
  # Listed explicitly, so a subvolume added to this filesystem later does not
  # make the default (every btrfs mountpoint) scrub the same device twice.
  services.btrfs.autoScrub = {
    enable = true;
    interval = "monthly";
    fileSystems = [ "/srv/media" ];
  };

  # The alert. Data here is single-copy, so a bad data block is one the
  # scrub cannot repair: it exits 3, and the unit fails. A scrub a suspend
  # cut short (nixpkgs cancels it before sleep on kernels older than 6.19)
  # fails and alerts too — it did not finish, and the next is a month away.
  systemd.services."btrfs-scrub@".unitConfig.OnFailure = "btrfs-scrub-failed@%i.service";
  systemd.services."btrfs-scrub-failed@" = {
    description = "Alert: btrfs scrub of %f failed";
    serviceConfig.Type = "oneshot";
    # Specifiers expand in ExecStart, not in the script it runs.
    scriptArgs = "%i %f";
    script = alert {
      unit = "btrfs-scrub@$1.service";
      subject = "desk: btrfs scrub of $2 failed";
      app = "btrfs";
      title = "Scrub of $2 failed";
    };
  };

  # THE footgun. Without this, a bulk SSD that fails to mount leaves Samba
  # serving an empty /srv/media *on the root filesystem* — and clients
  # cheerfully write into it. Silent, and you find out when the root disk fills.
  systemd.services.samba-smbd = {
    after = [ "srv-media.mount" ];
    requires = [ "srv-media.mount" ];
  };

  # Step 2: restic to the Hetzner Storage Box u676942, append-only.
  #
  # The box's authorized_keys pins /etc/restic/id_ed25519 to
  #   command="rclone serve restic --stdio --append-only restic/media",restrict
  # so whatever remote command restic sends is ignored, and the repository
  # path lives on the box, not here. desk can add snapshots and cannot delete
  # them: proved 2026-09-25, `forget` got 403 Forbidden and the snapshot
  # survived. Hence no pruneOpts — forget would fail every run. Retention is a
  # manual job with the offline prune key.
  #
  # Not managed by this repo: /etc/restic/media.password (the repository's
  # encryption key: no reset, lose it and the backup is unreadable) and
  # /etc/restic/id_ed25519. Both root 0600, listed in the README.
  services.restic.backups.media = {
    initialize = true;
    paths = [
      "/srv/media"
      # Claude sessions' state that stays on the root disk, in n8's home
      # (the rest is in /srv/media/principal, principal-state.nix): a small
      # registry with per-project state, and each project's memory. The
      # module hands these to restic as --files-from, which expands the
      # glob and skips, with a warning and no failure, a line that matches
      # nothing, so long as some other line matches (/srv/media always
      # does); checked with restic 0.20.0. Another file system than
      # /srv/media, which --one-file-system allows: it only stops restic
      # crossing out of each path given.
      "/home/n8/.claude/principal"
      "/home/n8/.claude/projects/*/memory"
    ];
    # Staging is a way station: what matters there is filed into the library,
    # which is backed up. And media-stage moving a file mid-run makes restic
    # exit 3 (snapshot saved, a file unreadable), a failure to systemd — the
    # 2026-09-26 false alarm.
    exclude = [
      "/srv/media/staging"
      # Immich's previews and playback encodes, rebuilt from the originals
      # by a rescan (hosts/desk/immich.nix). Its upload/, library/ and
      # backups/ (the database dumps) are kept.
      "/srv/media/immich/thumbs"
      "/srv/media/immich/encoded-video"
      # The live working state of Claude sessions (principal-state.nix) is
      # kept, but not the short-lived names its tools write through: a file
      # written atomically goes to a temporary name first and is renamed
      # into place, and a temporary gone before restic reads it is the same
      # exit 3. Anchored under that folder only. A kept file that vanishes
      # mid-run (a session deleting it) can still, rarely, give exit 3, as
      # staging once did. Not covered: a temporary name with no suffix (a
      # bare mkstemp name, `.<name>.<random>`), which no pattern here can
      # tell from a kept file; the tool writing one is to give it a suffix.
      "/srv/media/principal/**/*.tmp"
      "/srv/media/principal/**/*.part"
      "/srv/media/principal/**/.*.restoring"
      "/srv/media/principal/**/*.lock"
      # The same tools write the same way in the registry on the root disk
      # (paths, above).
      "/home/n8/.claude/principal/**/*.tmp"
      "/home/n8/.claude/principal/**/*.part"
      "/home/n8/.claude/principal/**/.*.restoring"
      "/home/n8/.claude/principal/**/*.lock"
      # The sessions' SQLite store, live (principal-store-backup.nix): read
      # as bytes while a session writes, the file and its -wal are caught at
      # different moments and can restore torn. Its checked daily copies in
      # store/backup/, made just before this unit runs (below), are kept:
      # they are under the path above.
      "/home/n8/.claude/principal/store/principal.db"
      "/home/n8/.claude/principal/store/principal.db-wal"
      "/home/n8/.claude/principal/store/principal.db-shm"
    ];
    repository = "rclone:";
    passwordFile = "/etc/restic/media.password";
    extraOptions = [ rcloneProgram ];
    # A run whose connection drops leaves its lock behind, and an exclusive
    # one (check's) blocks every later run until someone unlocks by hand: the
    # 2026-10-30 network drop mid-check. Plain unlock removes only stale
    # locks (on this host, a dead PID; elsewhere, over 30 minutes old), never
    # a live run's. Append-only still lets locks be deleted, proved that day.
    # The env has the repository and password; the -o has to be repeated.
    backupPrepareCommand = "${pkgs.restic}/bin/restic -o ${rcloneProgram} unlock";
    extraBackupArgs = [ "--exclude-caches" "--one-file-system" ];
    runCheck = true;
    # Samples, not a full download: ~15 GB/day at 730 GB, over Wi-Fi.
    # %% because the module puts this in ExecStart, where % is a specifier.
    checkOpts = [ "--read-data-subset=2%%" ];
    timerConfig = {
      OnCalendar = "daily";
      RandomizedDelaySec = "2h";
      Persistent = true; # catch up after downtime
      # No WakeSystem: this board's RTC has no alarm (rtc_cmos: "IRQ index 0
      # not found", "no alarms"), and with it set the timer fails to load —
      # "Failed to add realtime event source: Operation not supported".
    };
  };

  systemd.services.restic-backups-media = {
    # Same footgun as Samba: without the bulk SSD, restic would snapshot an
    # empty directory on the root filesystem and report success.
    # And the store's daily copy first (principal-store-backup.nix), so the
    # snapshot carries one made minutes before. Wants, not Requires: a failed
    # copy alerts on its own, and this still backs up the copies already
    # made.
    after = [ "srv-media.mount" "principal-store-backup.service" ];
    wants = [ "principal-store-backup.service" ];
    requires = [ "srv-media.mount" ];
    unitConfig.OnFailure = "restic-backups-media-failed.service";
  };

  # The alert, as for the scrub: mail and a pop-up (`alert`, at the top).
  systemd.services.restic-backups-media-failed = {
    description = "Alert: restic-backups-media failed";
    serviceConfig.Type = "oneshot";
    script = alert {
      unit = "restic-backups-media";
      subject = "desk: media backup failed";
      app = "restic";
      title = "Media backup failed";
    };
  };

  # The unit runs as root; ssh reads this system-wide known_hosts. The
  # non-default port makes the [host]:port form mandatory.
  # SHA256:XqONwb1S0zuj5A1CDxpOSuD2hnAArV1A3wKY7Z3sdgM, matched against
  # docs.hetzner.com/storage/storage-box/general on 2026-09-25.
  programs.ssh.knownHosts.storagebox = {
    hostNames = [ "[u676942.your-storagebox.de]:23" ];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIICf9svRenC/PLKIL9nk6K/pxQgoiFC41wTNvoIncOxs";
  };
}

# nix-config

Nix flake configuration for my machines. One repo, one lockfile, one commit per
change — every host here shares `modules/`, so a change to a shared module and
all the hosts that consume it lands atomically.

## Hosts

On every host, `rebuild` does the pull and the switch below in one command
([`modules/home/rebuild.nix`](modules/home/rebuild.nix)); the checkout is
`~/natb1/nix-config` everywhere.

Run the update from a clone of this repo **on the machine being updated** — a
host can only build and activate itself, and activation needs root on both
platforms. A host applies `main` **as locked**: it pulls and switches, and never
runs `nix flake update` itself (see [Updating inputs](#updating-inputs)).

### `wsl` — NixOS-WSL on the Windows desktop

```sh
cd ~/natb1/nix-config && git pull
sudo nixos-rebuild switch --flake .#wsl
```

If a switch restarts systemd (any nixpkgs bump that moves it), WSL loses its
`WSLInterop` binfmt entry and every `.exe` fails with `Exec format error` — which
fails the Windows-side home-manager steps. Run `wsl --shutdown` from Windows and
reopen the distro; boot re-registers interop and re-runs home-manager.

### `desk` — native NixOS on the desktop

```sh
cd ~/natb1/nix-config && git pull
sudo nixos-rebuild switch --flake .#desk
```

Or `Mod+Shift+R` in niri: pick a worktree of the repo (`main` is preselected)
and it runs `rebuild` there in a terminal. Opening it first removes worktrees and
branches already merged into `main` that no session is using. `desk` is the
desktop's Linux when NixOS is booted; `wsl` stays for Linux on bare-metal Windows. See
[`docs/desktop-migration.md`](docs/desktop-migration.md).

### `mba` — Apple Silicon MacBook Air

```sh
cd ~/natb1/nix-config && git pull
sudo darwin-rebuild switch --flake .#mba
```

Home-manager is integrated as a NixOS / nix-darwin module, so one rebuild does
both system and user config. There is no standalone `home-manager switch`
entry point.

## Setting up a device

What a switch cannot do: the sign-ins, passwords and pairings, once per
device. Everything desk serves — the media shares, the printer, the music
server — is **tailnet-only**, so Tailscale comes first on every device. What
each step creates is listed under [State this repo does not
manage](#state-this-repo-does-not-manage).

### Tailscale (every device)

| Device | Steps |
| --- | --- |
| desk, wsl | After the first switch, `sudo tailscale up` and follow the login URL ([`modules/nixos/tailscale.nix`](modules/nixos/tailscale.nix)). |
| mba | After the first switch, `sudo tailscale up` ([`modules/darwin/tailscale.nix`](modules/darwin/tailscale.nix) runs the open-source `tailscaled`, not the App Store app). |
| iPhone | Install **Tailscale** from the App Store, sign in to the same tailnet, and leave the VPN on. |

Check: `tailscale status` lists `desk`, and `tailscale ping desk` answers. The
short name `desk` works everywhere through MagicDNS.

### desk (once, after its first switch)

1. **Samba password** for the media shares: `sudo smbpasswd -a n8`. It is
   Samba's own, not the login password.
2. **Music server account:** open `http://desk:4533` and create the admin
   ([`hosts/desk/music.nix`](hosts/desk/music.nix)). Then start **Feishin**
   and add the server `http://localhost:4533` with that account. For
   `media-playlist` (playlists from a shell, and Claude's `media-playlist`
   skill), write the same account to `/etc/navidrome/login.env` as two
   lines, `NAVIDROME_USER=…` and `NAVIDROME_PASSWORD=…` (`sudoedit`; a
   switch, or `sudo systemd-tmpfiles --create`, makes it 0440 n8:media, so
   every member of the media group manages that account's playlists).
   Check: `media-playlist list`.
3. **Video server (Jellyfin):** open `http://desk:8096`, create the admin, and
   add the libraries listed in
   [`hosts/desk/jellyfin.nix`](hosts/desk/jellyfin.nix): `movies`, `tv`,
   `youtube` (as Home Videos) and `music`. Then start **Jellyfin Desktop** and
   add the server `http://localhost:8096`. Check: Dashboard → Playback →
   Transcoding shows VAAPI on the `12:00.0` render node.
4. **Book server (Kavita):** open `http://desk:5000`, create the admin, and add
   two libraries of type **Book**: `/srv/media/books` and `/srv/media/rpg`,
   the second with the exclude pattern `**/extras/*` in its settings, so
   each game's `extras/` stays out ([`hosts/desk/kavita.nix`](hosts/desk/kavita.nix)).
   Then the key file `media-stage` asks Kavita to scan with, once it has
   filed books or RPGs: `/etc/kavita/api-key`, one line, 0440 n8:media
   (which key is in it: the owner's private notes). On desk, paste it at the
   prompt of
   `( stty -echo; printf 'Kavita key: '; IFS= read -r key; stty echo; echo; printf '%s\n' "$key" | sudo install -m 0440 -o n8 -g media /dev/stdin /etc/kavita/api-key )`.
   Check: the next `media-stage apply` of books or RPGs ends with
   `Kavita: asked to rescan …`. Without the key, Kavita's folder watcher
   finds new files about six minutes later.
5. **Photo server (Immich):** open `http://desk:2283`, create the admin, and
   under Administration → External Libraries add `/srv/media/icloud` and
   `/srv/media/flickr` as import paths, then scan
   ([`hosts/desk/immich.nix`](hosts/desk/immich.nix)). Check: Flickr photos
   tagged `Flickr/date estimated` sit in their estimated years, not on the
   day of the scan. Then, for the phones' backup: an account per person,
   partner sharing both ways, the storage template on, and the database
   backup left on ([Step 6](docs/desktop-migration.md#step-6--from-icloud-photos-to-the-immich-app)).
6. **Soulseek (slskd):** write `/etc/slskd/credentials` (root, 0600) with
   the Soulseek account and a web UI login, then `sudo systemctl restart
   slskd` ([`hosts/desk/soulseek.nix`](hosts/desk/soulseek.nix)):
   `SLSKD_SLSK_USERNAME`, `SLSKD_SLSK_PASSWORD`, `SLSKD_USERNAME`,
   `SLSKD_PASSWORD`, one `NAME=value` per line. There is no port to forward:
   T-Mobile Home Internet is behind carrier-grade NAT. Check:
   `http://desk:5030` shows *Connected*, and Shares lists `music`, and
   `media-fetch search '<an album>' --kind music` lists candidates.
   **itch.io** (tabletop games, `media-fetch search … --kind rpg`): create an
   API key at itch.io → Settings → API keys and write it as
   `ITCH_API_KEY=<key>` to `/etc/itch/api.env` (a switch makes it 0440
   n8:media, [`hosts/desk/media-group.nix`](hosts/desk/media-group.nix)).
   Check: `media-fetch search unravel --kind rpg` lists an `itch.io` table.
7. **iPhone over Bluetooth** (notifications and texts,
   [`hosts/desk/iphone.nix`](hosts/desk/iphone.nix)):
   `tether --bt-status` should report MAP + PBAP + ANCS. Pair from
   `tether-gtk` (Devices) or `tether --bt-pair <phone address>`, and on the
   phone allow **Show Notifications** and **Sync Contacts**.
   `tether --bt-setup` names anything missing.
8. **Game streaming (Sunshine,**
   [`hosts/desk/streaming.nix`](hosts/desk/streaming.nix)**):** open
   `https://localhost:47990` on desk (from elsewhere,
   `ssh -L 47990:localhost:47990 desk` first and the same address there),
   accept its self-signed certificate, and create the web UI's login. Each
   client is paired there once: add the host `desk` in Moonlight, which
   shows a PIN, and enter it under **PIN**. Check: Moonlight lists
   **Desktop** under `desk`, and it shows the screen.
   **The second seat** (two players at once,
   [`hosts/desk/moonlight-seat.nix`](hosts/desk/moonlight-seat.nix)) is a
   Sunshine of its own, with its own login and pairings: the same at
   `https://localhost:49990` (tunnel port 49990), and the host
   `desk:49989` in Moonlight. Check: Moonlight lists **WoW (Lindsey)** and
   **WoW (Nate)** under it, and `udevadm info -q property
   /dev/input/eventN | grep ID_SEAT` reads `seat-moonlight` for each of the
   `Moonlight seat2 …` devices in `/proc/bus/input/devices` while it runs.
9. The rest (Google Drive, the restic backup) have their own
   steps in [State this repo does not manage](#state-this-repo-does-not-manage).

The printer needs nothing: the queue is declared
([`hosts/desk/printing.nix`](hosts/desk/printing.nix)). Check: `lpstat -t`
shows `brother` enabled and default.

### mba (once, after its first switch)

1. **Media shares.** The launchd agent in
   [`hosts/mba/desk.nix`](hosts/mba/desk.nix) mounts both at login and
   every five minutes while desk is up. The first time, macOS asks for the
   Samba password: enter it and tick **Remember this password in my
   keychain**. Check: `/Volumes/media` (the library, **read-only**) and
   `/Volumes/media-staging` (writable) both exist, and
   `touch /Volumes/media/x` fails.
2. **Printer.** Nothing to do: every switch runs `lpadmin` for the
   `desk_brother` queue. A switch made while desk was down only warns, so
   switch again once it is up. Check: `lpstat -p desk_brother`. To add it by
   hand, use Terminal, not the Add Printer window:
   `lpadmin -p desk_brother -D "Brother (desk)" -E -v ipp://desk/printers/brother -m everywhere`.
3. **ssh to desk,** for filing media (`ssh desk media-stage …`): nothing to
   do. The Mac's public key is in `services.sshAuthorizedKeys.keys` in
   [`modules/home/default.nix`](modules/home/default.nix), which every host
   accepts. A new device adds its key there. Check: `ssh desk true`.
4. **Music:** open **Feishin** (in `~/Applications/Home Manager Apps`), add
   the server `http://desk:4533`, and log in with the Navidrome account from
   desk step 2. The web player at `http://desk:4533` works too.
5. **A shell on desk that outlasts the connection:** in Ghostty (in
   `~/Applications/Home Manager Apps`), `ssh desk-term`
   attaches to desk's zellij session `main`, creating it the first time
   ([`modules/home/zellij.nix`](modules/home/zellij.nix)). `Ctrl+o d`
   detaches and leaves the panes running. Plain `ssh desk` is still a shell.
5. **Video:** open **Jellyfin Desktop** (beside Feishin), add the server
   `http://desk:8096`, and log in with the Jellyfin account from desk step 3.
6. **Books:** `http://desk:5000` in a browser, the Kavita account from desk
   step 4.
7. **Photos:** `http://desk:2283` in a browser, the Immich account from desk
   step 5.
8. **desk's screen, and WoW, over Moonlight:** open **Moonlight**
   (beside Feishin) and add two hosts, pairing each with the PIN it shows
   (desk step 8). `desk` is desk's own screen, its one entry **Desktop**,
   for using desk from here: a resolution of 3440x1440 (desk's own;
   anything else is scaled and letterboxed). `desk:49989` is the second
   seat, a screen of its own for WoW, one entry per account: a resolution
   of 2560x1600 (the panel's own pixels; less on a slow connection).
   **WoW (Lindsey and Nate)** there plays both side by side, each in half
   the screen; click a window to play it.
   For both, 60 FPS, and **Optimize mouse for remote desktop instead of
   games** off, so WoW's mouselook works. Starting an account here closes
   it on desk's screen, and Mod+D's **Battle.net (Nate)** or **(Lindsey)**
   at desk closes it here; Mod+D's **(all)** starts both at desk.
   Ctrl+Option+Shift+Q leaves a stream and its game running.

### iPhone (once)

1. **Tailscale**, as above.
2. **Printer.** iOS has no screen for a printer by address, so it takes a
   profile: AirDrop
   [`hosts/desk/airprint-desk.mobileconfig`](hosts/desk/airprint-desk.mobileconfig)
   from the Mac, then **Settings → Profile Downloaded → Install**. Check: the
   share sheet's Print lists **Brother on desk** and a page prints. (A
   profile can add a printer; it cannot install or configure an app.)
3. **Media in Files:** Files → ⋯ → **Connect to Server** → `smb://desk/media`,
   as **Registered User** `n8` with the Samba password. It is read-only; add
   `smb://desk/media-staging` too for putting files on the share (they are
   filed from there, [Filing a batch](docs/desktop-migration.md#filing-a-batch)).
4. **Music: Amperfy** from the App Store. Server `http://desk:4533`, the
   Navidrome account from desk step 2. Downloads play offline; CarPlay works.
   **Video:** **Jellyfin** from the App Store (free), server
   `http://desk:8096`. **Photos:** **Immich** from the App Store, server
   `http://desk:2283`, the phone owner's Immich account from desk step 5.
   It is also the phone's photo backup: Backup → *Recents*, Background
   Backup on, Background App Refresh on, and Tailscale's *VPN On Demand* on
   so it can reach desk; the first upload in the foreground, on the charger
   ([Step 6](docs/desktop-migration.md#step-6--from-icloud-photos-to-the-immich-app)). **Books:** `http://desk:5000` in Safari (Add to Home
   Screen), or **Readest** from the App Store for offline reading (EPUB, PDF,
   CBZ): add the OPDS URL from Kavita's user settings as an OPDS catalog
   (`http://desk:5000/api/opds/<key>`), and under KOReader Sync the server
   `http://desk:5000/api/koreader/<key>`, the Kavita username, any password,
   checksum **File Content**. Sync carries positions only; books come from the
   catalog, one download at a time.
5. **Notifications and texts on desk:** pair from desk (desk step 7); allow
   **Show Notifications** and **Sync Contacts** when the phone asks. If
   notifications stop while texts still arrive, turn Bluetooth off and on
   **on the phone**; desk shows an alert when this happens.

### Kobo (once)

The Kobo cannot run Tailscale, so it reaches Kavita over the home Wi-Fi,
where desk opens port 5000 for it
([`hosts/desk/kavita.nix`](hosts/desk/kavita.nix)). Beyond that, only mDNS
(5353/udp) and Tailscale's own port (41641/udp) are open there, as on every
interface; SSH is tailnet-only. It works only at home.

1. **Fix desk's LAN address.** The Kobo cannot resolve `desk`, so it needs
   an address that does not move. If the gateway offers a DHCP reservation,
   reserve desk's current address (`ip -4 addr show wlp14s0`) for its Wi-Fi
   MAC `f0:a6:54:14:9b:0d`. T-Mobile's gateways do not, so instead give
   desk's Wi-Fi profile a second, fixed address beside the DHCP one:

   ```sh
   con=$(nmcli -g GENERAL.CONNECTION device show wlp14s0)
   nmcli connection modify "$con" +ipv4.addresses 192.168.12.250/24
   nmcli connection up "$con"
   ```

   First check that nothing answers on the address (`ping -c 3
   192.168.12.250` gets no replies). The profile stays on DHCP
   (`ipv4.method auto`), so the gateway and DNS still come from the gateway.
   NetworkManager lists the fixed address first, so desk's own connections
   to the LAN come from `.250`; nothing depends on which address they use.
   Pick an address above any the gateway has handed out (its connected
   devices list shows them). The gateway cannot be told to keep it free, but
   desk now answers ARP and ping on it, which is what a gateway checks before
   handing an address out. Like the PSK, this lives in the NetworkManager
   profile under `/etc/NetworkManager/system-connections/`, not in this repo.
   Check: `ip -4 addr show wlp14s0` lists both addresses,
   `sudo iptables -S nixos-fw | grep 5000` shows the `wlp14s0` rule, and a
   phone on the Wi-Fi with Tailscale off opens `http://192.168.12.250:5000`.
2. **KOReader** on the Kobo (installed alongside Kobo's own reader). Add an
   OPDS catalog with the OPDS URL from Kavita's user settings (**3rd Party
   Clients**), with `desk` swapped for the address above:
   `http://192.168.12.250:5000/api/opds/<key>`, no username or password.
   Books downloaded from it read offline.
3. **Progress sync:** Tools → Progress sync → Custom sync server,
   `http://192.168.12.250:5000/api/koreader/<key>` (the same key, `koreader`
   in place of `opds`, no trailing slash). **Login**, not Register, with the
   Kavita username and any password: the key is the credential. Set the
   document matching method to **Binary** and turn on auto sync. Only books
   downloaded from Kavita sync, since Kavita matches a book by a hash of its
   file. Check: a page turned on the Kobo shows in Kavita's web reader.

## Updating inputs

`flake.lock` is shared by every host, and its routine writer is
[`.github/workflows/update-flake-lock.yml`](.github/workflows/update-flake-lock.yml).
Every day at 09:00 UTC it runs `nix flake update --commit-lock-file`, evaluates
every host (wsl, desk, mba) and runs the Linux module tests against the new
lock, and pushes the lock commit straight to `main` if they pass. There is no
PR to merge; if they fail, nothing is pushed and the run shows up red in
Actions. Trigger it by hand from the Actions tab when you want a bump sooner,
from `main` (the default): run from any other branch, the job is skipped.

Picking a bump up is then just the host commands above, on each machine, when
you choose. The gate proves the lock *evaluates*; it does not build or activate
anything, so preview before switching (next section) — especially the first
host after a nixpkgs bump.

A local `git status` showing `flake.lock` modified means something updated it
outside that workflow. Discard it (`git checkout flake.lock`) rather than
committing it, or the two machines end up on locks nobody else has.

Bumping by hand is still fine when you need one input now. Do it on one
machine, switch and check it, and only then push — the other hosts should never
pull a hand-made lock that has not been through a switch:

```sh
nix flake update nixpkgs --commit-lock-file    # or no input name, for all
sudo nixos-rebuild switch --flake .#wsl         # after previewing, as below
git push
```

## Layout

```
flake.nix          inputs, the shared home-manager wiring, and the host list
hosts/<host>/      per-machine config; nothing here is shared
modules/nixos/     shared by every Linux host
modules/darwin/    shared by every macOS host
modules/home/      shared by every host, every platform
tests/             module regression tests, exposed as flake checks
.github/workflows/ the daily flake.lock bump
scripts/           install, bootstrap and one-off maintenance scripts
docs/              migration plans and design notes
```

**Host vs. platform.** A module lives in `modules/` only if it evaluates
correctly on every host. Config that is specific to *one machine* lives under
`hosts/<host>/` — including its home-manager modules (`hosts/wsl/home/`).
A `pkgs.stdenv.hostPlatform.isLinux` guard is for behavior that genuinely differs by
*platform*; it is not a substitute for host scoping, because desk is also
Linux and would wrongly pick up WSL-only modules.

## Before and after a switch

```sh
nix flake check          # module tests; do this before any switch
```

Preview a change before applying it — build without activating, then diff the
closure against what is running:

```sh
nixos-rebuild build --flake .#wsl     # or: darwin-rebuild build --flake .#mba
nix store diff-closures /run/current-system ./result
```

Undo the last switch, or list what you can roll back to:

```sh
sudo nixos-rebuild switch --rollback   # wsl;  generations: nixos-rebuild list-generations
sudo darwin-rebuild --rollback         # mba;  generations: darwin-rebuild --list-generations
```

Both tools default to `<configurations>.$(hostname)`. The WSL host *is* named
`wsl`, so there the `#wsl` suffix is optional; the MacBook's hostname is not
`mba`, so there it is required.

After a lock bump, review the closure diff on one machine before switching the
rest.

### Adding a NixOS host

`desk` is the worked example. A new host needs:

- `hosts/<name>/default.nix`, importing `../../modules/nixos` and the
  `hardware-configuration.nix` that `nixos-generate-config` writes;
- a `nixosConfigurations.<name>` block in `flake.nix`, modelled on `desk`'s:
  `./hosts/<name>`, `home-manager.nixosModules.home-manager`, and the `home`
  helper with the host's `hostPlatform`, `homeDirectory` and any
  `./hosts/<name>/home` modules. Without the `home` helper the host evaluates
  but gets none of `modules/home`, nor the overlay and the unfree list.

Then use the `desk` commands with the new attribute.

`desk` itself was built from
[docs/desktop-migration.md](docs/desktop-migration.md): native NixOS on the
desktop's 1 TB NVMe, with its existing Windows install kept intact on the
2 TB one and, from Phase 4 of that plan, startable as a GPU-passthrough
guest. The WSL host stays alongside it, for Linux on bare-metal Windows.

Phase 6 of the plan will bring **Windows configuration into this repo** under
`hosts/desk/windows/` (not built yet): a Nix-rendered WinGet DSC profile that
Windows pulls and applies to itself. There is one Windows install, booted
either bare metal or virtualized, so one profile covers both. The name
`nix-config` is about the tool that generates the configuration, not a
restriction on what it configures.

## State this repo does not manage

These are provisioned by hand and a clean rebuild will not recreate them:

- `~/.config/nix/access-tokens.conf` — GitHub token for flake input resolution
  (mode 600, pulled in by `modules/home/nix.nix` via an optional `!include`).
  Without it `nix flake update` is rate-limited, but nothing breaks.
- SSH private keys. Only public keys live here
  (`modules/home/default.nix`).
- The `G:` Google Drive volume that `hosts/wsl/mounts.nix` mounts — it depends
  on Windows-side software running.
- `desk`'s Google Drive credentials, which `hosts/desk/gdrive.nix` mounts at
  `/mnt/g`. Two pieces, and each is useless without the other:
  `~/.config/rclone/rclone.conf` (mode 600, **encrypted**: the `gdrive`
  remote, its OAuth client, and a refresh token with full access to Drive),
  and its random password, which lives in gnome-keyring under
  `service=rclone`. Neither is backed up, on purpose: both can be recreated
  in a minute, and a copy elsewhere would only be a second place to leak the
  token from. The OAuth client comes from Google Cloud project
  `nix-config-509614`. To recreate, follow the comment at the top of
  `hosts/desk/gdrive.nix`; if only the token has expired,
  `rclone config reconnect gdrive:`.
- `desk`'s Samba password for n8, which the `media` and `media-staging`
  shares in `hosts/desk/media.nix` check. Samba keeps its own database, separate from
  Unix accounts; set it with `sudo smbpasswd -a n8`. On `mba` the same
  password sits in the login keychain, saved the first time
  `hosts/mba/desk.nix` mounts the share ("Remember this password").
- `desk`'s Navidrome accounts (`hosts/desk/music.nix`): the admin is created
  on the first visit to `http://desk:4533`, and Feishin on desk and Amperfy on
  the phone log in with it. The database in `/var/lib/navidrome` is rebuilt
  by a rescan if lost, except playlists, favourites and play counts; for
  those, Navidrome copies it nightly to `/var/lib/navidrome/backups`, which
  the media backup takes offsite (`hosts/desk/music.nix` has the restore).
  And `/etc/navidrome/login.env` (0440 n8:media), the account
  `media-playlist` logs in with, whoever in the media group runs it.
- `desk`'s Sunshine login and paired clients (`hosts/desk/streaming.nix`),
  in `~/.config/sunshine` (`sunshine_state.json`, and the host's key and
  certificate under `credentials/`). Lost, the login is made again and every
  client re-paired. The second seat's Sunshine (`hosts/desk/moonlight-seat.nix`)
  keeps the same in `~/.config/sunshine-seat2/sunshine`.
- `desk`'s Jellyfin and Kavita accounts and libraries
  (`hosts/desk/jellyfin.nix`, `hosts/desk/kavita.nix`): the admin of each is
  created on its first visit (`http://desk:8096`, `http://desk:5000`), and the
  libraries are added there. State is in `/var/lib/jellyfin` and
  `/var/lib/kavita` (watched state and reading progress are lost with it).
  Kavita's login-signing key, `/etc/kavita/token-key`, is generated on first
  start; deleting it only logs everyone out.
- `desk`'s Immich accounts, external libraries and settings
  (`hosts/desk/immich.nix`): the admin is created on the first visit to
  `http://desk:2283`, and the libraries are added there. The phones' uploads
  are in `/srv/media/immich` (immich's, 0700), backed up by restic with its
  nightly database dump in `backups/`; its `thumbs/` and `encoded-video/` are
  rebuilt by a rescan. Accounts, albums, faces, favourites and which upload
  is whose are in the `immich` PostgreSQL database: restored from that dump,
  or lost with it.
- `desk`'s key file for `media-stage`'s Kavita scans, `/etc/kavita/api-key`
  (0440 n8:media, one line; "desk (once, after its first switch)", step 4).
  Without it, new files wait for Kavita's folder watcher.
- `desk`'s restic credentials for the media backup in `hosts/desk/media.nix`,
  in `/etc/restic/` (root, dir 0700, files 0600). `media.password` is the
  repository's **encryption key**: there is no reset, and without it the
  backup on the Hetzner Storage Box is unreadable. `id_ed25519` is the SSH key
  the box's `authorized_keys` pins to append-only
  (`rclone serve restic --stdio --append-only restic/media`). A lost key is
  replaced by generating a new one and swapping the line on the box; a lost
  password cannot be replaced. See `docs/desktop-migration.md`, "Before any
  original is retired", for where the off-machine copies go.
- The offsite host's line for the key of the close job
  (`hosts/desk/principal-store-close.nix`), added by hand, once. The job makes
  the key itself on its first run, beside the media backup's and with the
  same name plus `-close`. Its public half goes on the host as the media
  backup's line does, append-only and `restrict`, but serving **a new, empty
  directory of its own**, never the media repository's. Until then every
  close fails and alerts. The repository's password is the media backup's. A
  lost key: delete both halves, run the job, swap the line.
  Check: `sudo restic-principal-close snapshots` lists only `store-close`
  snapshots. Restore: `sudo restic-principal-close restore latest --tag
  store-close --target DIR`, then `PRAGMA integrity_check` on the newest copy.
  Retention is manual, from the machine with the unrestricted key, one
  repository at a time and never an unfiltered `--keep-last`:
  `restic forget --tag store-close --keep-daily N --prune` there, and on the
  media repository with `--path /srv/media`. N is the owner's to choose:
  every close snapshot older than N days is deleted, and the store's states
  older than that go with it from this repository. Within the N days nothing
  is lost by keeping one a day, since each close snapshot holds the seven
  dated copies. Run with `--dry-run` first.
  Successful closes count against the start limit too: a fifth close within
  two hours does not run, and alerts. The job's size cap bounds what goes
  offsite for faults only: if the folder is swapped after the check, the
  bound is what restic uploads in four runs of 15 minutes.
- `desk`'s git repositories in `/srv/git` (`hosts/desk/git.nix`): working
  trees with no remote, made by hand with `git init`, and any ACLs on them
  (drlindsey's) set by hand. The directory is in the restic backup, so a lost one comes back with
  `restic restore --include /srv/git`.
- `desk`'s outgoing mail password, `/etc/msmtp/gmail-app-password` (root,
  0600), for `hosts/desk/mail.nix`: a Google app password for
  `nathan@natb1.com` (myaccount.google.com → Security → App passwords), no
  trailing newline needed. Without it, the backup and scrub alerts are
  desktop pop-ups only: no email.
  Check: `printf 'Subject: test\n\nhi\n' | sudo msmtp nathan@natb1.com`.
- `desk`'s WoW mail spool recipient, `/etc/wow-mail-spool/recipient` (root,
  0600, one line), for `hosts/desk/wow-mail-spool.nix`: the only address the
  spool's sender mails, the same line as the desk refresh's own
  `~/.local/state/wow-desk-refresh/recipient`. Made with
  `sudo install -D -m 0600 ~/.local/state/wow-desk-refresh/recipient /etc/wow-mail-spool/recipient`.
  Without it (or when msmtp refuses) a spooled file moves to `failed/`,
  unsent and kept, and the desk refresh's own email sends the deal a few
  minutes later (`journalctl -u wow-mail-spool`).
- `desk`'s Soulseek login, `/etc/slskd/credentials` (root, 0600): the
  Soulseek account and the slskd web UI's login (`hosts/desk/soulseek.nix`).
  The API key beside it, `/etc/slskd/api.env`, is generated on first start.
  `/var/lib/slskd` holds search and transfer history, disposable.
- `desk`'s itch.io API key, `/etc/itch/api.env` (0440 n8:media, one line
  `ITCH_API_KEY=…`), for media-fetch's tabletop-game searches and
  downloads. Replaced by making a new key at itch.io → Settings → API keys.
- `desk`'s Bluetooth bond with the iPhone (`/var/lib/bluetooth`) and Tether's
  settings (`~/.config/tether`), from pairing once — see
  `hosts/desk/iphone.nix`. Lost bond: unpair on the phone, pair again.

## Naming

The WSL host is `wsl`: that is `networking.hostName`, the Tailscale node name,
and what avahi publishes as `wsl.local`. Those move together.

The Windows-registered WSL **distro** name is still `NixOS` — that is registered
with Windows, not NixOS, so `wsl.exe -d NixOS` and the `//wsl$/NixOS/...` UNC
paths are unrelated to the hostname.

# wow-view: a read-only copy of the private wow-plan repo's two WoW Forever
# pages (the tracker and the Deals page), served by desk itself from its local
# store, for when claude.ai is out of reach. It runs wow-plan's
# forever/t52p/serve/wow_view.py (/srv/git/wow-plan, README.md "The desk
# view"), taken from origin/main. The data it shows stays in
# ~/.local/state/wow-store; this module only starts it.
#
# Tailnet-only, like the music server: it listens on loopback and on desk's
# tailscale0 address (read from `tailscale ip -4` at start), the firewall
# opens nothing for it, and the server itself answers only the addresses in
# its allow file. From the phone: http://desk:8752/tracker and /deals.
#
# ── Once by hand ──────────────────────────────────────────────────────────────
#
# Put each device's Tailscale address that may look at the pages on its own
# line of ~/.local/state/wow-store/view_allow.txt (127.0.0.1 is always
# allowed); the addresses stay out of this public repo. Until the server is
# on wow-plan's main, the service says so and waits.
#
# ── Safety ────────────────────────────────────────────────────────────────────
#
# - The files are copied out of origin/main (git show) into
#   ~/.local/state/wow-view and run from there; the checkout is never touched.
#   A new main reaches the server at its next start
#   (`systemctl --user restart wow-view`).
# - The server makes no network calls out, holds no claude.ai credentials,
#   and writes only its own local subtree of the store.
#
# Logs: `journalctl --user -u wow-view`.

{ config, pkgs, lib, ... }:

let
  repo = "/srv/git/wow-plan";
  stateDir = "${config.home.homeDirectory}/.local/state/wow-view";
  store = "${config.home.homeDirectory}/.local/state/wow-store";
  port = 8752;
  python = pkgs.python3.withPackages (ps: [ ps.tzdata ]);

  view = pkgs.writeShellApplication {
    name = "wow-view";
    runtimeInputs = [ pkgs.coreutils pkgs.gawk pkgs.getent pkgs.git pkgs.tailscale python ];
    text = ''
      # The WOW_VIEW_* overrides are for the flake check.
      own=''${WOW_VIEW_STATE:-${lib.escapeShellArg stateDir}}
      repo=''${WOW_VIEW_REPO:-${lib.escapeShellArg repo}}
      store=''${WOW_VIEW_STORE:-${lib.escapeShellArg store}}
      mkdir -p "$own" "$store"

      git -C "$repo" fetch --quiet origin main || echo "fetch failed; using the last fetched main"
      if ! git -C "$repo" cat-file -e origin/main:forever/t52p/serve/wow_view.py 2>/dev/null ||
         ! git -C "$repo" cat-file -e origin/main:forever/t52p/dash/index.html 2>/dev/null; then
        echo "forever/t52p/serve/wow_view.py is not on wow-plan's main yet; trying again in 10 minutes"
        sleep 600
        exit 1
      fi
      rm -rf "$own/serve.new"
      mkdir -p "$own/serve.new"
      # The files directly in forever/t52p/serve (not its subdirectories).
      while read -r _ type _ f; do
        [ "$type" = blob ] || continue
        git -C "$repo" show "origin/main:$f" >"$own/serve.new/$(basename "$f")"
      done < <(git -C "$repo" ls-tree origin/main forever/t52p/serve/)
      git -C "$repo" show origin/main:forever/t52p/dash/index.html >"$own/serve.new/deals-index.html"
      rm -rf "$own/serve.old"
      [ ! -e "$own/serve" ] || mv "$own/serve" "$own/serve.old"
      mv "$own/serve.new" "$own/serve"
      rm -rf "$own/serve.old"

      # desk's tailscale0 address; until Tailscale answers, loopback only
      # would hide the pages from the phone, so wait, then let systemd
      # restart the service.
      ip=''${WOW_VIEW_IP:-}
      for _ in $(seq 30); do
        [ -z "$ip" ] || break
        ip=$(tailscale ip -4 2>/dev/null | head -1) || ip=""
        [ -z "$ip" ] || break
        sleep 2
      done
      if [ -z "$ip" ]; then
        echo "no Tailscale address yet (tailscale ip -4); restarting"
        exit 1
      fi
      [ -e "$store/view_allow.txt" ] || : >"$store/view_allow.txt"

      # The loopback address this host's own name resolves to (on NixOS the
      # hostname maps to 127.0.0.2), so http://<hostname>:${toString port} works on
      # the host itself: bound, and allowed like 127.0.0.1 (wow_view.py --local,
      # once main's copy has it).
      bind="127.0.0.1" local=()
      if grep -qF -- '"--local"' "$own/serve/wow_view.py"; then
        if [ -n "''${WOW_VIEW_LOCAL+x}" ]; then
          lo=$WOW_VIEW_LOCAL
        else
          lo=$(getent ahostsv4 "$(cat /proc/sys/kernel/hostname)" | awk '$1 ~ /^127\./ && $1 != "127.0.0.1" && !n { print $1; n = 1 }') || lo=""
        fi
        if [ -n "$lo" ]; then bind="$bind,$lo" local=(--local "$lo"); fi
      fi

      exec python3 -I "$own/serve/wow_view.py" --root "$store" \
        --tracker "$store/pages/tracker.html" --deals-html "$own/serve/deals-index.html" \
        --port ${toString port} --bind "$bind,$ip" "''${local[@]}" --allow-file "$store/view_allow.txt"
    '';
  };
in
{
  home.packages = [ view ];

  systemd.user.services.wow-view = {
    Unit = {
      Description = "Desk's read-only copy of the WoW Forever pages (wow-plan wow_view.py)";
      RequiresMountsFor = [ "/srv/git" ];
    };
    Service = {
      Type = "simple";
      ExecStart = "${view}/bin/wow-view";
      NoNewPrivileges = true;
      Restart = "on-failure";
      RestartSec = "30s";
    };
    Install.WantedBy = [ "default.target" ];
  };
}

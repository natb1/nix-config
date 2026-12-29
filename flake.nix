{
  description = "Nix configuration for my machines";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    home-manager = {
      url = "github:nix-community/home-manager/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    claude-code-nix = {
      url = "github:sadjow/claude-code-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    darwin = {
      url = "github:nix-darwin/nix-darwin/master";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-wsl = {
      url = "github:nix-community/NixOS-WSL";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # Declarative partitioning for the `desk` host's bulk drive. Used at
    # install time (Phase 2) and for the fileSystems entries it generates from
    # the same declaration — see hosts/desk/disko.nix.
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # The libvirt domain for the Windows guest (Phase 4). Declared here rather
    # than in Phase 4 because flake inputs are cheap to carry and expensive to
    # add mid-install; the module is imported by `desk` but defines nothing
    # until virtualisation.libvirt is enabled.
    NixVirt = {
      url = "https://flakehub.com/f/AshleyYakeley/NixVirt/*.tar.gz";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # iPhone notifications and messages on `desk` over Bluetooth — see
    # hosts/desk/iphone.nix. Pinned to a rev in the URL, so the daily
    # `nix flake update` leaves it alone: it is a fast-moving beta that
    # changes how bluetoothd runs, so a bump is a deliberate edit here.
    tether = {
      url = "github:zackb/tether/779b8a4d970f3aa34f105fc9a84d06f186670ec1";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = inputs@{ self, nixpkgs, home-manager, claude-code-nix, darwin, nixos-wsl, ... }:
    let
      # direnv 2.37.1 checkPhase hangs when built from source; skip tests.
      direnvSkipTestsOverlay = final: prev: {
        direnv = prev.direnv.overrideAttrs (_: { doCheck = false; });
      };

      # claude-code-nix pins pkgs.claude-code to the sadjow fork that
      # modules/home/claude-code.nix installs. Recent nixpkgs ships its own
      # claude-code, so without this overlay eval still succeeds but resolves to
      # nixpkgs' build/version instead.
      overlay = nixpkgs.lib.composeManyExtensions [
        claude-code-nix.overlays.default
        direnvSkipTestsOverlay
      ];

      # Unfree packages, allowed by name rather than blanket-allowing.
      # google-chrome is desk's browser (hosts/desk/desktop.nix). Add names
      # here, not as a second allowUnfreePredicate in a host module: that
      # raises no error. nixpkgs.config definitions merge with recursiveUpdate,
      # so one predicate silently replaces the other, by module order, and the
      # losing side's packages fail with "has an unfree license". (A host that
      # wants its own names can set nixpkgs.config.allowUnfreePackages, a list
      # that does merge across modules and is ORed with this predicate.)
      unfreePredicate =
        pkg: builtins.elem (nixpkgs.lib.getName pkg) [
          "claude-code"
          "google-chrome"
          # hosts/desk/gaming.nix
          "steam"
          "steam-unwrapped"
          # hosts/desk/home/desktop.nix — the cursor theme. GPL-3 code, but
          # nixpkgs also lists the macOS artwork as unfree.
          "apple_cursor"
        ];

      # Home-manager wiring shared by every host. hostPlatform in-module is the
      # current idiom (the legacy `system` arg to nixosSystem/darwinSystem is
      # discouraged). `extraModules` carries the host-only home modules — see
      # hosts/wsl/home.
      home = { hostPlatform, homeDirectory, extraModules ? [ ] }: {
        nixpkgs.hostPlatform = hostPlatform;
        nixpkgs.overlays = [ overlay ];
        nixpkgs.config.allowUnfreePredicate = unfreePredicate;

        home-manager.useGlobalPkgs = true;
        home-manager.useUserPackages = true;
        home-manager.extraSpecialArgs = { inherit inputs; };

        # When a switch meets an unmanaged file it wants to own, back it up
        # (.backup) instead of aborting mid-activation. This option exists only
        # in the NixOS/nix-darwin module, not in standalone home-manager.
        home-manager.backupFileExtension = "backup";

        # lib.mkForce is load-bearing, not redundant. home-manager's own
        # nixos/common.nix derives home.homeDirectory from
        # config.users.users.n8.home at priority 100. On darwin, hosts/mba
        # defines no users.users.n8, so that derivation yields null and eval
        # fails with "not of type `absolute path'". mkForce (priority 50) makes
        # the value here win. Do not drop it.
        home-manager.users.n8 = { lib, ... }: {
          imports = [ ./modules/home ] ++ extraModules;
          home.username = lib.mkForce "n8";
          home.homeDirectory = lib.mkForce homeDirectory;
        };
      };

      # The platforms this repo actually targets: the WSL box and desk, the
      # native NixOS desktop (x86_64-linux), and the Apple Silicon Mac
      # (aarch64-darwin).
      # x86_64-darwin is deliberately absent — nixpkgs 26.11 dropped support for
      # it, so listing it breaks `nix flake check --all-systems`.
      systems = [ "x86_64-linux" "aarch64-darwin" ];
      forAllSystems = fn: nixpkgs.lib.genAttrs systems (system: fn {
        pkgs = nixpkgs.legacyPackages.${system};
        inherit system;
      });
    in
    {
      nixosConfigurations.wsl = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs; };
        modules = [
          nixos-wsl.nixosModules.default
          ./hosts/wsl
          home-manager.nixosModules.home-manager
          (home {
            hostPlatform = "x86_64-linux";
            homeDirectory = "/home/n8";
            extraModules = [ ./hosts/wsl/home ];
          })
        ];
      };

      # The native desktop. Built from docs/desktop-migration.md; it boots
      # NixOS on the 1 TB NVMe and (from Phase 4) runs the existing Windows
      # install as a GPU-passthrough guest off the 2 TB one.
      nixosConfigurations.desk = nixpkgs.lib.nixosSystem {
        specialArgs = { inherit inputs; };
        modules = [
          # Reached via `inputs` rather than the outputs argument list, which
          # does not name disko — matching how the list above is written.
          inputs.disko.nixosModules.disko
          inputs.NixVirt.nixosModules.default
          inputs.tether.nixosModules.tether
          ./hosts/desk
          home-manager.nixosModules.home-manager
          (home {
            hostPlatform = "x86_64-linux";
            homeDirectory = "/home/n8";
            extraModules = [
              ./hosts/desk/home
              ./modules/home/claude-remote-control.nix
            ];
          })
        ];
      };

      darwinConfigurations.mba = darwin.lib.darwinSystem {
        specialArgs = { inherit inputs; };
        modules = [
          ./hosts/mba
          home-manager.darwinModules.home-manager
          (home {
            hostPlatform = "aarch64-darwin";
            homeDirectory = "/Users/n8";
            extraModules = [
              ./hosts/mba/home.nix
              ./modules/home/claude-remote-control.nix
            ];
          })
        ];
      };

      packages = forAllSystems ({ pkgs, ... }: {
        # Media filing for /srv/media (docs/desktop-migration.md, "Layout on
        # the share"); `nix run .#media-stage -- --help`.
        media-stage = pkgs.callPackage ./pkgs/media-stage { };
        # Search and download into a staging batch; `nix run .#media-fetch -- --help`.
        media-fetch = pkgs.callPackage ./pkgs/media-fetch { };
        # The music server's playlists; `nix run .#media-playlist -- --help`.
        media-playlist = pkgs.callPackage ./pkgs/media-playlist { };
      });

      # Module regression tests. `nix flake check` is the gate before a switch.
      checks = forAllSystems ({ pkgs, ... }:
        let
          claudeDaemonTests = pkgs.callPackage ./tests/claude-daemon.test.nix { };
        in
        {
          claude-daemon-test-suite = claudeDaemonTests.claude-daemon-test-suite;
          # Its unit and pipeline tests run in the build.
          media-stage = pkgs.callPackage ./pkgs/media-stage { };
          media-fetch = pkgs.callPackage ./pkgs/media-fetch { };
          media-playlist = pkgs.callPackage ./pkgs/media-playlist { };
        }
        // claudeDaemonTests.claude-daemon-tests
        # desk's niri config, parsed by the niri that will read it. A typo in
        # the KDL is otherwise only found at the next tty1 login, where it is
        # expensive: niri.service dies, and tty1 is the session. Linux only —
        # niri does not build for darwin.
        // nixpkgs.lib.optionalAttrs pkgs.stdenv.hostPlatform.isLinux {
          # Every directory tmpfiles makes under /srv/media keeps group write.
          # On them the group bits are the media group's ACL mask
          # (hosts/desk/media-group.nix), and `d` reapplies the mode on every
          # switch: a 0755 there left the group read-only in rpg/ and the
          # other library folders until someone reset the mask by hand.
          media-acl-mask =
            let
              lib = nixpkgs.lib;
              rules = self.nixosConfigurations.desk.config.systemd.tmpfiles.rules;
              parse = r: lib.splitString " " r;
              under = r: let f = parse r; in builtins.length f > 2
                && builtins.elem (builtins.elemAt f 0) [ "d" "z" "Z" ]
                && lib.hasPrefix "/srv/media" (builtins.elemAt f 1)
                # Private to n8 and outside media-acl (principal-state.nix);
                # no rule makes it today, and one that did would be 0700.
                && builtins.elemAt f 1 != "/srv/media/principal";
              groupWrite = r:
                let m = builtins.elemAt (parse r) 2; in
                m == "-" || builtins.elem
                  (builtins.substring (builtins.stringLength m - 2) 1 m) [ "7" "6" "3" "2" ];
              bad = builtins.filter (r: under r && !(groupWrite r)) rules;
            in
            pkgs.runCommand "media-acl-mask" { } ''
              ${lib.optionalString (bad != [ ]) ''
                echo "tmpfiles rules under /srv/media without group write:" >&2
                printf '  %s\n' ${lib.escapeShellArgs bad} >&2
                exit 1
              ''}
              touch "$out"
            '';
          # desk's claude-remote-control units, every user's and every repo's.
          # Sessions get no root (see the module's "No root from a session"):
          # NoNewPrivileges must be set and PATH must leave out
          # /run/wrappers/bin. A store path in PATH would change the
          # unit on unrelated switches and restart rc, killing its sessions.
          # With stdout sent to null, stderr must name the journal, or it
          # follows stdout and rc's startup errors are lost too.
          claude-remote-control-unit =
            let
              lib = nixpkgs.lib;
              # "<user>/<unit>" for every claude-remote-control[-<name>] unit.
              units = lib.concatMapAttrs (user: u:
                lib.mapAttrs' (n: s: lib.nameValuePair "${user}/${n}" s)
                  (lib.filterAttrs (n: _: lib.hasPrefix "claude-remote-control" n)
                    u.systemd.user.services))
                self.nixosConfigurations.desk.config.home-manager.users;
              problems = lib.concatLists (lib.mapAttrsToList (user: s:
                let
                  env = lib.toList (s.Service.Environment or [ ]);
                  path = lib.findFirst (lib.hasPrefix "PATH=") "" env;
                in
                lib.optional ((s.Service.NoNewPrivileges or false) != true)
                  "${user}: NoNewPrivileges is not set"
                ++ lib.optional (lib.hasInfix "/run/wrappers" path)
                  "${user}: PATH has /run/wrappers: ${path}"
                ++ lib.optional (lib.hasInfix "/nix/store/" path)
                  "${user}: PATH has a store path: ${path}"
                ++ lib.optional ((s.Service.StandardOutput or null) == "null"
                  && (s.Service.StandardError or null) != "journal")
                  "${user}: StandardOutput is null but StandardError is not journal"
              ) units);
            in
            pkgs.runCommand "claude-remote-control-unit" { } ''
              ${lib.optionalString (units == { }) ''
                echo "no claude-remote-control unit on desk" >&2
                exit 1
              ''}
              ${lib.optionalString (problems != [ ]) ''
                printf '%s\n' ${lib.escapeShellArgs problems} >&2
                exit 1
              ''}
              echo "checked: ${lib.concatStringsSep " " (lib.attrNames units)}"
              touch "$out"
            '';
          # desk's WoW desk refresh (hosts/desk/home/wow-desk-refresh.nix):
          # an unattended Claude session, so it must never prompt, never skip
          # permission checks, load no user or repo settings, and get no
          # root, like the rc units. Checked on the rendered unit files, the
          # built script and the settings it passes, not on the .nix source.
          wow-desk-refresh-unit =
            let
              lib = nixpkgs.lib;
              c = self.nixosConfigurations.desk.config;
              hm = c.home-manager.users.n8;
              unit = n: hm.xdg.configFile."systemd/user/${n}".source;
              script = lib.head (lib.splitString " " (lib.head (lib.toList
                hm.systemd.user.services.wow-desk-refresh.Service.ExecStart)));
              # No timer on desk's WoW services (your request of 2026-12-03:
              # "nothing should be running on a periodic cron").
              wowTimers = lib.filter (n: lib.hasPrefix "wow-" n) (lib.attrNames hm.systemd.user.timers)
                ++ lib.filter (n: n == "fpl-history" || lib.hasPrefix "wow-" n) (lib.attrNames c.systemd.user.timers);
            in
            pkgs.runCommand "wow-desk-refresh-unit" { nativeBuildInputs = [ pkgs.jq ]; } ''
              fail() { echo "wow-desk-refresh: $*" >&2; exit 1; }
              svc=${unit "wow-desk-refresh.service"}
              grep -qx 'NoNewPrivileges=true' "$svc" || fail "NoNewPrivileges is not set"
              grep '^Environment=PATH=' "$svc" | grep -q /run/wrappers && fail "PATH has /run/wrappers"
              ${lib.optionalString (wowTimers != [ ]) "fail 'timers left: ${lib.concatStringsSep " " wowTimers}'"}
              # Once at login instead: the refresh, the collections and the TSM copy.
              grep -qx 'WantedBy=default.target' ${unit "wow-desk-login.service"} || fail "wow-desk-login is not started at login"
              login=$(sed -n 's/^ExecStart=//p' ${unit "wow-desk-login.service"})
              for u in wow-desk-collect-snapshot wow-sales-rp wow-desk-refresh wow-tsm-sync; do
                grep -qF "$u.service" "$login" || fail "wow-desk-login does not start $u"
              done
              # A new realm or character is watched at once.
              grep -q '^PathChanged=.*/WTF/Account/%I$' ${unit "wow-desk-refresh-acct@.path"} || fail "no per-account directory path template"
              grep -qx 'Unit=wow-desk-refresh-accounts.service' ${unit "wow-desk-refresh-acct@.path"} || fail "the account path starts another unit"
              grep -qx 'Unit=wow-desk-refresh-accounts.service' ${unit "wow-desk-refresh-realm@.path"} || fail "the realm path starts another unit"
              # Desk is the record: an unchanged trigger is a no-op, and the
              # alerts re-run on any input that changed during the run.
              grep -qF 'state/desk-inputs' ${script} || fail "no desk-mode no-op on unchanged inputs"
              grep -qF 'state/alerts-inputs' ${script} || fail "the alerts' inputs are not recorded"
              grep -q '^PathChanged=.*/%I/SavedVariables/ForeverPlanLog.lua$' ${unit "wow-desk-refresh-sv@.path"} ||
                fail "no per-account path template"
              # The stock fast path: each account's save starts it, as a oneshot.
              grep -q '^PathChanged=.*/%I/SavedVariables/ForeverPlanLog.lua$' ${unit "wow-desk-stock-fast@.path"} ||
                fail "no per-account stock fast path template"
              grep -qx 'Unit=wow-desk-stock-fast.service' ${unit "wow-desk-stock-fast@.path"} || fail "the stock fast path starts another unit"
              grep -qx 'Type=oneshot' ${unit "wow-desk-stock-fast.service"} || fail "the stock fast path is not a oneshot"
              grep -qx 'NoNewPrivileges=true' ${unit "wow-desk-stock-fast.service"} || fail "the stock fast path has no NoNewPrivileges"
              grep -q '^PathChanged=.*/%I/SavedVariables/GearQuestForever.lua$' ${unit "wow-desk-refresh-gq@.path"} ||
                fail "no per-character GearQuest path template"
              grep -qF '/*/*/*/SavedVariables/GearQuestForever.lua' ${script} || fail "GearQuest's files are not in the hashes"
              grep -q '^PathChanged=.*/\.local/state/wow-desk-refresh/snapshot$' ${unit "wow-desk-refresh-snapshot.path"} ||
                fail "the snapshot stamp does not trigger the refresh"
              grep -qx 'NoNewPrivileges=true' ${unit "wow-desk-refresh-snapshot.service"} || fail "the snapshot watcher has no NoNewPrivileges"
              grep -q 'state/snapshot' ${script} || fail "the snapshot stamp is not in the hashes"
              grep -q 'state/retry' ${script} || fail "the script does not go again on a retry"
              # The fast path: desk_refresh.py fast before the full session,
              # and its steps' session; on unless the unit says --no-fast.
              grep -qF 'python3 -I forever/t52p/desk_refresh.py fast' ${script} || fail "the script has no fast path"
              grep -qF 'desk refresh fast steps v1' ${script} || fail "the fast path does not check for its steps marker"
              grep -qF 'state/fast/steps.txt' ${script} || fail "the fast path's session is not started from fast/steps.txt"
              grep -q '^ExecStart=.*--no-fast' "$svc" && fail "the fast path is off"
              grep -qx 'TimeoutStartSec=270min' "$svc" || fail "TimeoutStartSec does not cover the fast path's and the quick table's sessions"
              # TSM: the downloadTime of the four blocks tsm_region.py reads.
              grep -qF 'AUCTIONDB_(REGION_SALE|REGION_STAT|NON_COMMODITY_SCAN_STAT|NON_COMMODITY_DATA)' ${script} ||
                fail "the TSM hash does not cover the four blocks' downloadTime"
              # The alerts, on every trigger and on a new collection.
              grep -qF 'python3 -I forever/t52p/desk_refresh.py alerts' ${script} || fail "the script has no alerts"
              grep -qF 'desk refresh alerts v1' ${script} || fail "the alerts do not check for their marker"
              grep -qF 'python3 -I forever/t52p/desk_refresh.py alerts --tables' ${script} || fail "the alerts do not write the Deals tables"
              grep -qF 'T/prices_broad/_deals-rp.json' ${script} || fail "the alerts do not wait for a seeded store"
              grep -qF "! -name '*-health.eml'" ${script} || fail "health emails are listed as the alerts'"
              grep -q '^PathChanged=.*/\.local/state/wow-store/collected$' ${unit "wow-desk-refresh-collected.path"} ||
                fail "a new collection does not trigger the refresh"
              grep -qx 'Unit=wow-desk-refresh.service' ${unit "wow-desk-refresh-collected.path"} || fail "the collection path starts another unit"
              grep -q '^PathChanged=.*/\.local/state/wow-sales-rp/days$' ${unit "wow-desk-refresh-sales.path"} ||
                fail "new sales counts do not trigger the refresh"
              grep -qx 'Unit=wow-desk-refresh.service' ${unit "wow-desk-refresh-sales.path"} || fail "the sales path starts another unit"
              grep -q '^PathChanged=.*/\.local/state/wow-desk-refresh/snapshot$' ${unit "wow-sales-rp.path"} ||
                fail "a new snapshot does not start the sales collector"
              # Claude blocked, and the poller's finish check.
              grep -qF 'claude-blocked-until' ${script} || fail "no usage-limit back-off"
              grep -qF 'desk_refresh\\.py done' ${script} || fail "the poller does not look for desk_refresh.py done"
              grep -qF 'prepare --steps v3' ${script} || fail "no steps v3 prompt"
              grep -qF 'desk refresh steps v3' ${script} || fail "steps v3 is not gated on its marker"

              # The session's command line, from the built script.
              s=${script}
              grep -qi -e dangerously -e bypassPermissions "$s" && fail "the script can skip permission checks"
              grep -q '"''${claude_args\[@\]}"' "$s" || fail "the session is not started with claude_args"
              grep -q '"''${claude_args_v3\[@\]}"' "$s" || fail "a steps v3 session is not started with claude_args_v3"
              # Both command lines: v2's (Gmail, the recipient) and v3's (neither).
              for v in claude_args claude_args_v3; do
              args=$(grep "^$v=(" "$s") || fail "no $v line in $s"
              for want in "--bg " "--permission-mode dontAsk " "--setting-sources local " "--settings /nix/store/"; do
                case " ''${args#"$v"=(}" in *" $want"*) ;; *) fail "$v: the session is not started with $want" ;; esac
              done

              # The settings it loads.
              set=$(sed -n "s|.*--settings \(/nix/store/[^ ]*\.json\).*|\1|p" <<<"$args")
              [ -f "$set" ] || fail "no settings file in $v"
              if [ "$v" = claude_args_v3 ]; then
                jq -e '.permissions.allow | index("mcp__claude_ai_Gmail__send_message") | not' "$set" >/dev/null ||
                  fail "a steps v3 session may send Gmail"
                grep -q 'email recipient' <<<"$args" && fail "a steps v3 session is told the recipient"
              else
                jq -e '.permissions.allow | index("mcp__claude_ai_Gmail__send_message")' "$set" >/dev/null ||
                  fail "a steps v2 session has no Gmail"
              fi
              jq -e '.disableBypassPermissionsMode == "disable" and .permissions.defaultMode == "dontAsk"' "$set" >/dev/null ||
                fail "bypass mode is not disabled"
              jq -e '.permissions.allow | map(select(startswith("Bash("))) ==
                ["Bash(python3 -I forever/t52p/desk_refresh.py prepare:*)", "Bash(python3 -I forever/t52p/desk_refresh.py run:*)", "Bash(python3 -I forever/t52p/desk_refresh.py done:*)"]' "$set" >/dev/null ||
                fail "Bash is allowed more than the three desk_refresh.py steps"
              jq -e '.permissions.allow | map(select(test("^(Edit|Write)") and (test("wow-desk-refresh/\\*\\*\\)$|worktrees/desk-refresh/\\*\\*\\)$") | not))) == []' "$set" >/dev/null ||
                fail "writes are allowed outside the state dir and the worktree"
              jq -e '.permissions.deny | index("Bash(git:*)") and index("Bash(gh:*)")' "$set" >/dev/null ||
                fail "git and gh are not denied"
              jq -e '.permissions.deny | map(select(test("^(Edit|Write)\\(.*/wow-desk-refresh/mail-spool/\\*\\*\\)$"))) | length == 2' "$set" >/dev/null ||
                fail "the session may write into the mail spool"

              # The hook, run on sample calls.
              hook=$(jq -r '.hooks.PreToolUse[] | select(.matcher == "^(Artifact|Bash)$") | .hooks[0].command' "$set")
              [ -x "$hook" ] || fail "no PreToolUse hook on Artifact and Bash"
              try() { local rc=0; printf '%s' "$2" | "$hook" 2>/dev/null || rc=$?; [ "$rc" = "$1" ] || fail "hook: expected exit $1, got $rc, for $2"; }
              try 0 '{"tool_name":"Bash","tool_input":{"command":"python3 -I forever/t52p/desk_refresh.py prepare"}}'
              try 2 '{"tool_name":"Bash","tool_input":{"command":"python3 -I forever/t52p/desk_refresh.py prepare; ls"}}'
              try 0 '{"tool_name":"Bash","tool_input":{"command":"python3 -I forever/t52p/desk_refresh.py run --out W/out"}}'
              try 0 '{"tool_name":"Bash","tool_input":{"command":"python3 -I forever/t52p/desk_refresh.py done --out W/out"}}'
              try 2 '{"tool_name":"Bash","tool_input":{"command":"git push"}}'
              try 2 '{"tool_name":"Bash","tool_input":{"command":"ls"}}'
              try 2 '{"tool_name":"Bash","tool_input":{"command":"python3 -I forever/t52p/desk_refresh.py run; git push"}}'
              try 2 '{"tool_name":"Bash","tool_input":{"command":"python3 -I forever/t52p/desk_refresh.py run $(git push)"}}'
              try 2 '{"tool_name":"Bash","tool_input":{"command":"python3 -I forever/t52p/desk_refresh.py run\ngit push"}}'
              try 0 '{"tool_name":"Artifact","tool_input":{"url":"u","file_path":"f","asset":true}}'
              try 2 '{"tool_name":"Artifact","tool_input":{"action":"delete","url":"u"}}'
              try 2 '{"tool_name":"Artifact","tool_input":{"action":"delete","url":"u","path":"0123"}}'
              done
              touch "$out"
            '';
          # The refresh script's control flow, run with stub claude and
          # python3 on a scratch repo, worktree and state dir: the fast path
          # runs before any session on a new snapshot, its steps start a
          # desk-refresh-fast session, the full session always follows (also
          # when fast fails), --no-fast skips it, and a snapshot the fast path
          # already ran on does not run it again.
          wow-desk-refresh-flow =
            let
              hm = self.nixosConfigurations.desk.config.home-manager.users.n8;
              script = nixpkgs.lib.head (nixpkgs.lib.splitString " " (nixpkgs.lib.head (nixpkgs.lib.toList
                hm.systemd.user.services.wow-desk-refresh.Service.ExecStart)));
              claudeStub = pkgs.writeShellScriptBin "claude" ''
                set -eu
                case "$*" in
                  "agents --json --all")
                    for f in "$STUB/sessions"/*; do
                      [ -e "$f" ] || continue
                      i=$(basename "$f"); n=$(cat "$f"); echo $((n + 1)) >"$f"
                      if [ "$n" = 0 ]; then st=busy; else st=idle; fi
                      printf '{"id":"%s","sessionId":"%s","status":"%s"}\n' "$i" "$i" "$st"
                    done | ${pkgs.jq}/bin/jq -s .
                    ;;
                  "agents --json") echo "[]" ;;
                  "stop "* | "rm "*) ;;
                  *)
                    name=""; prev=""
                    for a in "$@"; do [ "$prev" = -n ] && name=$a; prev=$a; done
                    k=$(ls "$STUB/sessions" | wc -l); id=$(printf 'a%x' $((k + 10)))
                    echo 0 >"$STUB/sessions/$id"
                    v=""
                    # " v3": the v3 settings (no Gmail); " p3": the v3 prompt.
                    case "$*" in *settings-v3.json*) v=" v3" ;; esac
                    case "$*" in *"prepare --steps v3"*) v="$v p3" ;; esac
                    echo "session $name$v" >>"$STUB/log"
                    # The session's own run sends an email.
                    if [ -e "$STUB/session-email" ]; then
                      mkdir -p "$WOW_DESK_REFRESH_STATE/mail-spool/sent"
                      echo mail >"$WOW_DESK_REFRESH_STATE/mail-spool/sent/$(date +%s%N)-deal.eml"
                      rm -f "$STUB/session-email"
                    fi
                    mkdir -p "$HOME/.claude/projects/p"
                    t="$HOME/.claude/projects/p/$id.jsonl"
                    # $STUB/session-mode: done (the default), nodone (idle
                    # without desk_refresh.py done) or limit (the usage limit,
                    # the text in $STUB/limit-text).
                    case "$(cat "$STUB/session-mode" 2>/dev/null || echo done)" in
                      done)
                        echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"python3 -I forever/t52p/desk_refresh.py done --out W/out"}}]}}' >"$t"
                        echo '{"type":"assistant","message":{"content":[{"type":"text","text":"done"}]}}' >>"$t"
                        ;;
                      nodone) echo '{"type":"assistant","message":{"content":[{"type":"text","text":"Still applying the batches"}]}}' >"$t" ;;
                      limit) ${pkgs.jq}/bin/jq -cn --arg t "$(cat "$STUB/limit-text")" '{type:"assistant",message:{content:[{type:"text",text:$t}]}}' >"$t" ;;
                    esac
                    # A new collection while the session runs.
                    if [ -e "$STUB/collect-during" ]; then
                      date +%s%N >"$WOW_DESK_REFRESH_STORE/collected"
                      rm -f "$STUB/collect-during"
                    fi
                    echo "backgrounded · $id · $name"
                    ;;
                esac
              '';
              pythonStub = pkgs.writeShellScriptBin "python3" ''
                echo "python3 $*" >>"$STUB/log"
                case "$*" in
                  *"desk_refresh.py fast"*)
                    case "$(cat "$STUB/fast-mode")" in
                      fail) exit 1 ;;
                      steps) mkdir -p "$WOW_DESK_REFRESH_STATE/fast"; echo "send it" >"$WOW_DESK_REFRESH_STATE/fast/steps.txt" ;;
                    esac
                    ;;
                  *"desk_refresh.py quick"*)
                    case "$(cat "$STUB/quick-mode")" in
                      fail) exit 1 ;;
                      steps) mkdir -p "$WOW_DESK_REFRESH_STATE/quick"; echo "upload it" >"$WOW_DESK_REFRESH_STATE/quick/steps.txt" ;;
                    esac
                    ;;
                  *"desk_refresh.py alerts"*)
                    # An email root sent: the spool's sent/ gains a file.
                    if [ -e "$STUB/alerts-email" ]; then
                      mkdir -p "$WOW_DESK_REFRESH_STATE/mail-spool/sent"
                      echo mail >"$WOW_DESK_REFRESH_STATE/mail-spool/sent/$(date +%s%N)-deal.eml"
                      rm -f "$STUB/alerts-email"
                    fi
                    # New sales counts land while the alerts run.
                    if [ -e "$STUB/sales-in-alerts" ]; then
                      echo day >"$WOW_DESK_REFRESH_SALES_DAYS/$(date +%s%N).json"
                      rm -f "$STUB/sales-in-alerts"
                    fi
                    # A new collection lands while the alerts run.
                    if [ -e "$STUB/collect-in-alerts" ]; then
                      date +%s%N >"$WOW_DESK_REFRESH_STORE/collected"
                      rm -f "$STUB/collect-in-alerts"
                    fi
                    # The alerts seed the store from the session cache.
                    if [ -e "$STUB/alerts-seed" ]; then
                      mkdir -p "$WOW_DESK_REFRESH_STORE/T/prices_broad"
                      echo '{}' >"$WOW_DESK_REFRESH_STORE/T/_meta.json"
                      echo '{}' >"$WOW_DESK_REFRESH_STORE/T/prices_broad/_deals-rp.json"
                      echo '{}' >"$WOW_DESK_REFRESH_STORE/T/prices_broad/_tsm-region-0.json"
                      rm -f "$STUB/alerts-seed"
                    fi
                    # The health email root sends meanwhile.
                    if [ -e "$STUB/alerts-health" ]; then
                      mkdir -p "$WOW_DESK_REFRESH_STATE/mail-spool/sent"
                      echo mail >"$WOW_DESK_REFRESH_STATE/mail-spool/sent/$(date +%s%N)-health.eml"
                      rm -f "$STUB/alerts-health"
                    fi
                    # A game save lands while the alerts run.
                    if [ -e "$STUB/save-in-alerts" ]; then
                      echo saved-during-the-alerts >"$WOW_DESK_REFRESH_ACCOUNTS/A/SavedVariables/ForeverPlanLog.lua"
                      rm -f "$STUB/save-in-alerts"
                    fi
                    # The alerts stopped (exit 3) while the file exists.
                    if [ -s "$STUB/alerts-rc" ]; then exit "$(cat "$STUB/alerts-rc")"; fi
                    ;;
                esac
              '';
            in
            pkgs.runCommand "wow-desk-refresh-flow" { nativeBuildInputs = [ pkgs.git ]; } ''
              fail() { echo "wow-desk-refresh flow: $*" >&2; [ -f "$STUB/log" ] && cat "$STUB/log" >&2; exit 1; }
              export HOME=$TMPDIR/home XDG_RUNTIME_DIR=$TMPDIR STUB=$TMPDIR/stub
              export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
              export WOW_DESK_REFRESH_STATE=$TMPDIR/state WOW_DESK_REFRESH_REPO=$TMPDIR/repo WOW_DESK_REFRESH_WORKTREE=$TMPDIR/wt
              export WOW_DESK_REFRESH_ACCOUNTS=$TMPDIR/accounts WOW_DESK_REFRESH_STORE=$TMPDIR/store
              export WOW_DESK_REFRESH_SALES_DAYS=$TMPDIR/sales-days
              mkdir -p "$WOW_DESK_REFRESH_STORE" "$WOW_DESK_REFRESH_SALES_DAYS"
              sv=$WOW_DESK_REFRESH_ACCOUNTS/A/SavedVariables/ForeverPlanLog.lua
              mkdir -p "$HOME" "$STUB/sessions" "$TMPDIR/src/forever/t52p" "$WOW_DESK_REFRESH_STATE" "$(dirname "$sv")"
              echo save0 >"$sv"
              touch -d '-1 hour' "$sv"
              echo none >"$STUB/quick-mode"
              printf '## The desk refresh
' >"$TMPDIR/src/README.md"
              printf '# desk refresh steps v2
# desk refresh fast steps v1
# desk refresh quick steps v1
' >"$TMPDIR/src/forever/t52p/desk_refresh.py"
              git -C "$TMPDIR/src" init -q -b main
              git -C "$TMPDIR/src" add -A
              git -C "$TMPDIR/src" commit -qm src
              git clone -q "$TMPDIR/src" "$WOW_DESK_REFRESH_REPO"
              export WOW_DESK_REFRESH_PYBIN=${pythonStub}/bin
              export PATH=${claudeStub}/bin:${pythonStub}/bin:$PATH
              go() { : >"$STUB/log"; echo "$1" >"$STUB/fast-mode"; shift; ${script} "$@" >"$TMPDIR/out.txt" 2>&1 || fail "the script failed: $(cat "$TMPDIR/out.txt")"; }
              first() { grep -n -m 1 "$1" "$STUB/log" | cut -d: -f1; }

              # A new snapshot, a Deal email due: fast, then its session, then the full session.
              echo one >"$WOW_DESK_REFRESH_STATE/snapshot"
              go steps
              f=$(first 'desk_refresh.py fast') s=$(first '^session ')
              [ -n "$f" ] && [ -n "$s" ] && [ "$f" -lt "$s" ] || fail "fast did not run before the first session"
              [ "$(grep -c '^session ' "$STUB/log")" = 2 ] || fail "not two sessions (fast, then full)"
              grep '^session ' "$STUB/log" | head -1 | grep -q '^session desk-refresh-fast-' || fail "the first session is not the fast one"
              grep '^session ' "$STUB/log" | tail -1 | grep -q '^session desk-refresh-[0-9]' || fail "the full session did not follow"
              [ "$(grep -c 'desk_refresh.py fast' "$STUB/log")" = 1 ] || fail "fast ran more than once for one snapshot"
              [ ! -e "$WOW_DESK_REFRESH_STATE/fast/steps.txt" ] || fail "steps.txt was left behind"

              # 2000 worktrees listed after $wt (~180 KB of `git worktree
              # list --porcelain`, no checkouts): the worktree check must read
              # it all, not let git die of SIGPIPE under pipefail.
              head=$(git -C "$WOW_DESK_REFRESH_REPO" rev-parse HEAD)
              for i in $(seq -w 1 2000); do
                d=$WOW_DESK_REFRESH_REPO/.git/worktrees/z$i
                mkdir -p "$d" "$TMPDIR/z/$i"
                echo "$TMPDIR/z/$i/.git" >"$d/gitdir"
                echo "$head" >"$d/HEAD"
                echo ../.. >"$d/commondir"
                echo "gitdir: $d" >"$TMPDIR/z/$i/.git"
              done

              # Nothing changed: nothing runs.
              go steps
              [ ! -s "$STUB/log" ] || fail "an unchanged source ran something"

              # A new snapshot and a failing fast: the full session still runs.
              echo two >"$WOW_DESK_REFRESH_STATE/snapshot"
              go fail
              grep -q 'desk_refresh.py fast' "$STUB/log" || fail "fast did not run"
              [ "$(grep -c '^session desk-refresh-[0-9]' "$STUB/log")" = 1 ] || fail "a failing fast stopped the full session"
              grep -q 'is not a worktree of' "$TMPDIR/out.txt" && fail "many worktrees listed after \$wt: $(cat "$TMPDIR/out.txt")"
              [ "$(git -C "$WOW_DESK_REFRESH_REPO" worktree list --porcelain | grep -c '^worktree ')" = 2002 ] ||
                fail "the 2000 worktrees after \$wt were not all listed"

              # --force with the snapshot fast already ran on: no fast, the full session.
              go steps --force
              grep -q 'desk_refresh.py fast' "$STUB/log" && fail "fast ran again for a snapshot it already ran on"
              [ "$(grep -c '^session desk-refresh-[0-9]' "$STUB/log")" = 1 ] || fail "--force ran no full session"

              # --no-fast: a new snapshot, no fast, the full session.
              echo three >"$WOW_DESK_REFRESH_STATE/snapshot"
              go steps --no-fast
              grep -q 'desk_refresh.py fast' "$STUB/log" && fail "--no-fast ran fast"
              [ "$(grep -c '^session ' "$STUB/log")" = 1 ] || fail "--no-fast ran no full session"

              # A game save, a new table: quick, then its session, then the full session
              # (the snapshot --no-fast left gets its fast path first).
              save() { echo "$1" >"$sv"; touch -d '-1 hour' "$sv"; echo "$2" >"$STUB/quick-mode"; }
              save save1 steps
              go steps
              q=$(first 'desk_refresh.py quick') s=$(first '^session desk-refresh-quick-') f=$(first '^session desk-refresh-[0-9]')
              [ -n "$q" ] && [ -n "$s" ] && [ -n "$f" ] && [ "$q" -lt "$s" ] && [ "$s" -lt "$f" ] ||
                fail "not quick, then its session, then the full session"
              [ "$(grep -c 'desk_refresh.py quick' "$STUB/log")" = 1 ] || fail "quick ran more than once for one save"
              [ "$(grep -c '^session desk-refresh-[0-9]' "$STUB/log")" = 1 ] || fail "not one full session"
              [ ! -e "$WOW_DESK_REFRESH_STATE/quick/steps.txt" ] || fail "quick's steps.txt was left behind"

              # --force with that save already exported: no quick.
              go steps --force
              grep -q 'desk_refresh.py quick' "$STUB/log" && fail "quick ran for a save the full run already exported"
              [ "$(grep -c '^session desk-refresh-[0-9]' "$STUB/log")" = 1 ] || fail "--force ran no full session"

              # A save and no new table: quick, no session of its own, the full session.
              save save2 none
              go steps
              grep -q 'desk_refresh.py quick' "$STUB/log" || fail "quick did not run"
              grep -q 'desk_refresh.py fast' "$STUB/log" && fail "a game save ran fast"
              [ "$(grep -c '^session ' "$STUB/log")" = 1 ] || fail "quick with no new table started a session"

              # A failing quick: the full session still runs.
              save save3 fail
              go steps
              grep -q 'desk_refresh.py quick' "$STUB/log" || fail "quick did not run"
              [ "$(grep -c '^session desk-refresh-[0-9]' "$STUB/log")" = 1 ] || fail "a failing quick stopped the full session"

              # --no-quick: a save, no quick, the full session.
              save save4 steps
              go steps --no-quick
              grep -q 'desk_refresh.py quick' "$STUB/log" && fail "--no-quick ran quick"
              [ "$(grep -c '^session ' "$STUB/log")" = 1 ] || fail "--no-quick ran no full session"

              # ── The poller, the usage limit and the hashes ──
              st=$WOW_DESK_REFRESH_STATE
              # Steps v2: an idle session counts as finished without
              # desk_refresh.py done (the v2 steps stop without it), and the
              # hashes are recorded.
              echo four >"$st/snapshot"
              echo nodone >"$STUB/session-mode"
              before=$(cat "$st/source-hashes")
              go none
              grep -q 'has not run desk_refresh.py done' "$TMPDIR/out.txt" && fail "a v2 session without done was polled"
              [ "$(cat "$st/source-hashes")" != "$before" ] || fail "a v2 session without done did not record the hashes"
              echo done >"$STUB/session-mode"

              # The usage limit: the reset time parsed (two hours on), no
              # session while it holds, the hashes not recorded.
              echo five >"$st/snapshot"
              echo limit >"$STUB/session-mode"
              printf "You've hit your weekly limit · resets %s (America/New_York)" \
                "$(TZ=America/New_York TZDIR=${pkgs.tzdata}/share/zoneinfo date -d '+2 hours 5 minutes' '+%b %-d, %-I:%M%P')" >"$STUB/limit-text"
              before=$(cat "$st/source-hashes")
              go none
              grep -q "usage limit is reached" "$TMPDIR/out.txt" || fail "the usage limit was not noticed"
              b=$(cat "$st/claude-blocked-until") now=$(date +%s)
              [ "$b" -gt $((now + 6600)) ] && [ "$b" -lt $((now + 8000)) ] || fail "the reset time was not parsed: $b, now $now"
              [ "$(cat "$st/source-hashes")" = "$before" ] || fail "the hashes were recorded after the usage limit"
              echo done >"$STUB/session-mode"
              go none
              grep -q '^session ' "$STUB/log" && fail "a session started while Claude is blocked"
              grep -q 'Claude is blocked until' "$TMPDIR/out.txt" || fail "no blocked message"
              # Blocked, a new snapshot: the fast path still runs (its spooled
              # Deal emails need no Claude), and still no session.
              echo five-b >"$st/snapshot"
              go none
              grep -q 'desk_refresh.py fast' "$STUB/log" || fail "a new snapshot while Claude is blocked ran no fast path"
              grep -q '^session ' "$STUB/log" && fail "a session started while Claude is blocked (fast)"
              # A time-only reset already past today is tomorrow's.
              rm -f "$st/claude-blocked-until"
              echo limit >"$STUB/session-mode"
              printf "You've hit your session limit · resets %s (America/New_York)" \
                "$(TZ=America/New_York TZDIR=${pkgs.tzdata}/share/zoneinfo date -d '-1 hour' '+%-I:%M%P')" >"$STUB/limit-text"
              go none
              b=$(cat "$st/claude-blocked-until") now=$(date +%s)
              [ "$b" -gt $((now + 79000)) ] && [ "$b" -lt $((now + 86400)) ] || fail "a past time-only reset is not tomorrow's: $b, now $now"
              # A reset time that does not parse: an hour.
              rm -f "$st/claude-blocked-until"
              echo limit >"$STUB/session-mode"
              printf "You've hit your weekly limit · resets soon" >"$STUB/limit-text"
              go none
              b=$(cat "$st/claude-blocked-until") now=$(date +%s)
              [ "$b" -gt $((now + 3500)) ] && [ "$b" -le $((now + 3600)) ] || fail "an unparsed reset time is not an hour: $b, now $now"
              echo 0 >"$st/claude-blocked-until"
              echo done >"$STUB/session-mode"
              go none
              [ "$(grep -c '^session desk-refresh-[0-9]' "$STUB/log")" = 1 ] || fail "no session once the block expired"

              # ── The alerts (main gains the alerts marker) ──
              commit() { printf '%s\n' "$@" >"$TMPDIR/src/forever/t52p/desk_refresh.py"; git -C "$TMPDIR/src" commit -qam "$1"; }
              commit '# desk refresh steps v2' '# desk refresh fast steps v1' '# desk refresh quick steps v1' '# desk refresh alerts v1'
              # The store is not seeded and there is no session cache: the
              # fast path still runs, and no alerts.
              echo six-a >"$st/snapshot"
              go none
              grep -q 'desk_refresh.py alerts' "$STUB/log" && fail "the alerts ran on a store that is not seeded"
              grep -q 'desk_refresh.py fast' "$STUB/log" || fail "a store that is not seeded ran no fast path"
              # Not seeded, with a session cache: one alerts run seeds it,
              # and the fast path no longer runs.
              mkdir -p "$st/cache/have"
              echo '{}' >"$st/cache/meta.json"
              touch "$STUB/alerts-seed"
              echo six-b >"$st/snapshot"
              go none
              [ "$(grep -c 'desk_refresh.py alerts' "$STUB/log")" = 1 ] || fail "a seedable store got no one alerts run"
              grep -q 'desk_refresh.py fast' "$STUB/log" && fail "the fast path ran once the alerts seeded the store"
              [ -e "$WOW_DESK_REFRESH_STORE/T/prices_broad/_deals-rp.json" ] || fail "the stub did not seed"
              echo six >"$st/snapshot"
              go none
              grep -q 'desk_refresh.py alerts --tables' "$STUB/log" || fail "a new snapshot ran no alerts with the tables"
              grep -q 'desk_refresh.py fast' "$STUB/log" && fail "the fast path ran beside the alerts"
              [ "$(grep -c '^session desk-refresh-[0-9]' "$STUB/log")" = 1 ] || fail "no full session after the alerts"
              # Every trigger runs the alerts, also with no source changed.
              go none
              grep -q 'desk_refresh.py alerts' "$STUB/log" || fail "an unchanged trigger ran no alerts"
              grep -q '^session ' "$STUB/log" && fail "an unchanged trigger started a session"
              # A collection while the session runs: the alerts run then.
              echo seven >"$st/snapshot"
              touch "$STUB/collect-during"
              go none
              [ "$(grep -c 'desk_refresh.py alerts' "$STUB/log")" = 2 ] || fail "a collection during the session ran no alerts"
              s=$(first '^session ') a=$(grep -n 'desk_refresh.py alerts' "$STUB/log" | tail -1 | cut -d: -f1)
              [ "$a" -gt "$s" ] || fail "the second alerts did not run during the session"
              grep 'desk_refresh.py alerts' "$STUB/log" | tail -1 | grep -q -- '--tables --lock-timeout 5$' ||
                fail "the alerts during the session do not wait at most 5 seconds for their lock"
              grep 'desk_refresh.py alerts' "$STUB/log" | head -1 | grep -q -- '--lock-timeout' &&
                fail "the trigger's own alerts got the short lock wait"
              # Alerts that stop (exit 3): the collection stays due and they
              # run again before the exit (two stopped runs end it) ...
              date +%s%N >"$WOW_DESK_REFRESH_STORE/collected"
              echo 3 >"$STUB/alerts-rc"
              go none
              [ "$(grep -c 'desk_refresh.py alerts' "$STUB/log")" = 3 ] || fail "stopped alerts were not run again before the exit"
              cmp -s "$WOW_DESK_REFRESH_STORE/collected" "$st/alerts-collected" && fail "stopped alerts marked the collection handled"
              # ... and the next trigger runs them; once they exit 0, it is handled.
              rm "$STUB/alerts-rc"
              go none
              [ "$(grep -c 'desk_refresh.py alerts' "$STUB/log")" = 1 ] || fail "not one alerts run once they succeed"
              cmp -s "$WOW_DESK_REFRESH_STORE/collected" "$st/alerts-collected" || fail "alerts that exited 0 did not mark the collection handled"
              # New sales counts while the alerts run count as a collection:
              # the alerts run again before the exit, and then they are handled.
              touch "$STUB/sales-in-alerts"
              go none
              [ "$(grep -c 'desk_refresh.py alerts' "$STUB/log")" = 2 ] || fail "new sales counts during the alerts ran no second alerts"
              go none
              [ "$(grep -c 'desk_refresh.py alerts' "$STUB/log")" = 1 ] || fail "handled sales counts ran the alerts again"
              # --no-alerts: the fast path again.
              echo eight >"$st/snapshot"
              go none --no-alerts
              grep -q 'desk_refresh.py alerts' "$STUB/log" && fail "--no-alerts ran the alerts"
              grep -q 'desk_refresh.py fast' "$STUB/log" || fail "--no-alerts ran no fast path"

              # ── Steps v3: publishing only, coalesced ──
              commit '# desk refresh steps v2' '# desk refresh steps v3' '# desk refresh fast steps v1' '# desk refresh quick steps v1' '# desk refresh alerts v1'
              # A game save, the last session an hour ago: a v3 session at once, no quick table.
              save save5 steps
              touch -d '-1 hour' "$st/session-started"
              go none
              [ "$(grep -c '^session desk-refresh-[0-9]* v3 p3$' "$STUB/log")" = 1 ] || fail "a save ran no v3 session (v3 settings and prompt)"
              grep -q 'desk_refresh.py quick' "$STUB/log" && fail "steps v3 ran the quick table"
              # A save 10 minutes after the last session's start: it waits.
              save save6 none
              touch -d '-594 seconds' "$st/session-started"
              go none
              grep -q 'waiting until' "$TMPDIR/out.txt" || fail "a save within 10 minutes of a session did not wait"
              [ "$(grep -c '^session ' "$STUB/log")" = 1 ] || fail "the save's session did not follow the wait"
              # New data only, not playing, published an hour ago: deferred.
              touch -d '-3 hours' "$sv"
              touch -d '-1 hour' "$st/session-started" "$st/published"
              echo nine >"$st/snapshot"
              before=$(cat "$st/source-hashes")
              go none
              grep -q '^session ' "$STUB/log" && fail "a snapshot while not playing started a session within 3 hours"
              grep -q 'publish deferred' "$TMPDIR/out.txt" || fail "no deferred message"
              [ "$(cat "$st/source-hashes")" = "$before" ] || fail "a deferred publish recorded the hashes"
              # A collection that lands during the first alerts, the publish
              # deferred: the alerts run again before the exit.
              touch "$STUB/collect-in-alerts"
              go none
              grep -q 'publish deferred' "$TMPDIR/out.txt" || fail "no deferred message (collection)"
              [ "$(grep -c 'desk_refresh.py alerts' "$STUB/log")" = 2 ] || fail "a collection during the alerts got no second alerts run"
              # ... and once nothing was published for 3 hours: a session.
              touch -d '-4 hours' "$st/session-started" "$st/published"
              go none
              [ "$(grep -c '^session ' "$STUB/log")" = 1 ] || fail "new data did not publish after 3 hours"
              # Playing (a save 30 minutes ago), the last session 40 minutes ago: a session.
              touch -d '-30 minutes' "$sv"
              touch -d '-40 minutes' "$st/session-started" "$st/published"
              echo ten >"$st/snapshot"
              go none
              [ "$(grep -c '^session ' "$STUB/log")" = 1 ] || fail "new data while playing did not publish after 30 minutes"
              # Playing, the last session 10 minutes ago: deferred.
              touch -d '-10 minutes' "$st/session-started" "$st/published"
              echo eleven >"$st/snapshot"
              go none
              grep -q '^session ' "$STUB/log" && fail "new data while playing published within 30 minutes"
              # An email sent by the alerts, nothing else new: a session, once.
              touch -d '-10 minutes' "$st/session-started" "$st/published"
              touch "$STUB/alerts-email"
              go none
              [ "$(grep -c '^session ' "$STUB/log")" = 1 ] || fail "an email sent did not publish once"
              grep -q 'an email was sent$' "$TMPDIR/out.txt" || fail "the publish was not for the email"
              go none
              grep -q '^session ' "$STUB/log" && fail "an email already published started another session"
              # A health email root sent while the alerts ran: not listed, no session.
              touch "$STUB/alerts-health"
              go none
              grep -q '^session ' "$STUB/log" && fail "a health email sent during the alerts started a session"
              grep -q -- '-health.eml' "$st/sent-unpublished" && fail "a health email was listed as the alerts'"
              # The session's own run sends an email: no repass for it.
              save save7 none
              touch -d '-1 hour' "$st/session-started"
              touch "$STUB/session-email"
              go none
              [ "$(grep -c '^session ' "$STUB/log")" = 1 ] || fail "a session's own email caused a repass"
              go none
              grep -q '^session ' "$STUB/log" && fail "a session's own email started another session"
              # An idle v3 session that never ran desk_refresh.py done is
              # polled to its deadline, and its sources stay due.
              save save8 none
              touch -d '-1 hour' "$st/session-started"
              echo nodone >"$STUB/session-mode"
              before=$(cat "$st/source-hashes")
              export WOW_DESK_REFRESH_DEADLINE=12
              go none
              unset WOW_DESK_REFRESH_DEADLINE
              grep -q 'has not run desk_refresh.py done' "$TMPDIR/out.txt" || fail "an idle v3 session without done was taken as finished"
              grep -q 'deadline reached' "$TMPDIR/out.txt" || fail "the v3 session without done was not polled to its deadline"
              [ "$(cat "$st/source-hashes")" = "$before" ] || fail "the hashes were recorded after a session that did not finish"
              echo done >"$STUB/session-mode"
              touch -d '-1 hour' "$st/session-started"
              go none
              [ "$(grep -c '^session desk-refresh-[0-9]' "$STUB/log")" = 1 ] || fail "the sources a failed session left were not run again"
              [ "$(cat "$st/source-hashes")" != "$before" ] || fail "the hashes were not recorded after a finished session"
              # --no-alerts under v3: the fast path's session keeps Gmail
              # (not the v3 settings).
              echo twelve >"$st/snapshot"
              go steps --no-alerts
              grep '^session ' "$STUB/log" | head -1 | grep -qx 'session desk-refresh-fast-[0-9]*' ||
                fail "the fast session under v3 did not get the Gmail settings"

              # ── Desk is the record (no timers, 2026-12-03) ──
              echo '{"master": "desk"}' >"$WOW_DESK_REFRESH_STORE/master.json"
              export WOW_DESK_REFRESH_APPDATA=$TMPDIR/AppData.lua
              tsm() { printf 'LoadData("AUCTIONDB_REGION_SALE","Forever-US",[[return {downloadTime=%s,fields={}}]])\n' "$1" >"$WOW_DESK_REFRESH_APPDATA"; }
              tsm 100
              go none
              grep -q 'desk_refresh.py alerts --tables' "$STUB/log" || fail "desk mode ran no alerts on new inputs"
              grep -q '^session ' "$STUB/log" && fail "desk mode started a session"
              # Nothing new (a login, a retry's stamp): nothing runs.
              go none
              grep -q 'desk_refresh.py alerts' "$STUB/log" && fail "desk mode ran the alerts with no input changed"
              grep -q 'no input changed since the last alerts run' "$TMPDIR/out.txt" || fail "no no-op message"
              # TSM rewrites AppData.lua with the same download: nothing runs.
              touch -d '+1 minute' "$WOW_DESK_REFRESH_APPDATA"
              go none
              grep -q 'desk_refresh.py alerts' "$STUB/log" && fail "a TSM rewrite with the same download ran the alerts"
              # A new download: the alerts.
              tsm 200
              go none
              [ "$(grep -c 'desk_refresh.py alerts' "$STUB/log")" = 1 ] || fail "a new TSM download ran not one alerts run"
              # A game save while the alerts run: they run again before the exit.
              save save9 none
              touch "$STUB/save-in-alerts"
              go none
              [ "$(grep -c 'desk_refresh.py alerts' "$STUB/log")" = 2 ] || fail "a save during the alerts ran no second alerts run"
              go none
              grep -q 'desk_refresh.py alerts' "$STUB/log" && fail "a handled save ran the alerts again"
              # A merge on main: the alerts on its code.
              commit '# desk refresh steps v2' '# desk refresh steps v3' '# desk refresh fast steps v1' '# desk refresh quick steps v1' '# desk refresh alerts v1' '# merged'
              go none
              [ "$(grep -c 'desk_refresh.py alerts' "$STUB/log")" = 1 ] || fail "a merge ran not one alerts run"
              # --force: the alerts regardless.
              go none --force
              grep -q 'desk_refresh.py alerts' "$STUB/log" || fail "--force ran no alerts in desk mode"
              touch "$out"
            '';
          # desk's Claude-free collection (hosts/desk/home/wow-desk-collect.nix):
          # three oneshot services with no root, their timers and the snapshot
          # stamp's path unit, as rendered.
          wow-desk-collect-unit =
            let
              hm = self.nixosConfigurations.desk.config.home-manager.users.n8;
              unit = n: hm.xdg.configFile."systemd/user/${n}".source;
            in
            pkgs.runCommand "wow-desk-collect-unit" { } ''
              fail() { echo "wow-desk-collect: $*" >&2; exit 1; }
              for c in snapshot ahl health; do
                case $c in
                  snapshot) svc=${unit "wow-desk-collect-snapshot.service"} ;;
                  ahl) svc=${unit "wow-desk-collect-ahl.service"} ;;
                  health) svc=${unit "wow-desk-collect-health.service"} ;;
                esac
                grep -qx 'NoNewPrivileges=true' "$svc" || fail "$c: NoNewPrivileges is not set"
                grep -qx 'Type=oneshot' "$svc" || fail "$c: not a oneshot"
                grep -qx "ExecStart=/nix/store/[^ ]*/bin/wow-desk-collect $c" "$svc" || fail "$c: ExecStart does not run wow-desk-collect $c"
                grep -q '^Environment=PATH=.*/run/wrappers' "$svc" && fail "$c: PATH has /run/wrappers"
              done
              ${nixpkgs.lib.optionalString (builtins.any (n: nixpkgs.lib.hasPrefix "wow-desk-collect" n) (builtins.attrNames hm.systemd.user.timers))
                "fail 'a collection timer is left (2026-12-03: every run follows an event)'"}
              grep -qx 'TimeoutStartSec=30min' ${unit "wow-desk-collect-ahl.service"} || fail "the AHledger run has no 30-minute timeout"
              # AHledger, chained to the snapshot event (<store>/ahl-due).
              grep -q '^PathChanged=.*/\.local/state/wow-store/ahl-due$' ${unit "wow-desk-collect-ahl.path"} || fail "ahl-due does not start AHledger"
              grep -qx 'Unit=wow-desk-collect-ahl.service' ${unit "wow-desk-collect-ahl.path"} || fail "the AHledger path starts another unit"
              p=${unit "wow-desk-collect-snapshot.path"}
              grep -q '^PathChanged=.*/\.local/state/wow-desk-refresh/snapshot$' "$p" || fail "the snapshot stamp does not start the collection"
              grep -qx 'Unit=wow-desk-collect-snapshot.service' "$p" || fail "the snapshot path starts another unit"
              touch "$out"
            '';
          # The collection script on a scratch repo: nothing runs until every
          # script is on main; then each subcommand runs main's
          # desk_collect.py, copied into the tools dir, with the spec's
          # arguments. The fake desk_collect.py only logs its arguments.
          wow-desk-collect-flow =
            let
              hm = self.nixosConfigurations.desk.config.home-manager.users.n8;
              script = nixpkgs.lib.head (nixpkgs.lib.splitString " " (nixpkgs.lib.head (nixpkgs.lib.toList
                hm.systemd.user.services.wow-desk-collect-snapshot.Service.ExecStart)));
            in
            pkgs.runCommand "wow-desk-collect-flow" { nativeBuildInputs = [ pkgs.git ]; } ''
              fail() { echo "wow-desk-collect flow: $*" >&2; cat "$TMPDIR/out.txt" >&2 || true; exit 1; }
              export HOME=$TMPDIR/home XDG_RUNTIME_DIR=$TMPDIR
              export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
              export WOW_DESK_COLLECT_STATE=$TMPDIR/own WOW_DESK_COLLECT_REPO=$TMPDIR/repo WOW_DESK_COLLECT_STORE=$TMPDIR/store
              export WOW_DESK_COLLECT_BNET=$TMPDIR/bnet WOW_DESK_COLLECT_AHL=$TMPDIR/ahl WOW_DESK_COLLECT_REFRESH=$TMPDIR/refresh
              export STUB_LOG=$TMPDIR/log
              mkdir -p "$HOME" "$TMPDIR/src/forever/t52p"
              cd "$TMPDIR/src"
              printf 'import os, sys\nopen(os.environ["STUB_LOG"], "a").write(" ".join(sys.argv[1:]) + "\\n")\n' >forever/t52p/desk_collect.py
              for f in bnet_collect merge_history ahl_collect; do echo "# $f" >"forever/t52p/$f.py"; done
              git init -q -b main
              git add -A
              git commit -qm src
              git clone -q "$TMPDIR/src" "$TMPDIR/repo"
              cd "$TMPDIR"
              run() { : >"$STUB_LOG"; ${script} "$@" >"$TMPDIR/out.txt" 2>&1 || fail "wow-desk-collect $* failed"; }

              # store_mirror.py is not on main yet: nothing runs.
              run snapshot
              grep -q 'store_mirror.py is not on wow-plan.s main yet' "$TMPDIR/out.txt" || fail "no 'not on main yet' line"
              [ ! -s "$STUB_LOG" ] || fail "desk_collect.py ran with a script missing"

              echo '# store_mirror' >"$TMPDIR/src/forever/t52p/store_mirror.py"
              git -C "$TMPDIR/src" add -A
              git -C "$TMPDIR/src" commit -qm all
              t=$TMPDIR/own/tools
              run snapshot
              [ "$(cat "$STUB_LOG")" = "snapshot --tools $t --archive-dir $TMPDIR/bnet --root $TMPDIR/store" ] || fail "snapshot: $(cat "$STUB_LOG")"
              for f in desk_collect bnet_collect store_mirror merge_history ahl_collect; do
                cmp -s "$t/$f.py" "$TMPDIR/src/forever/t52p/$f.py" || fail "$f.py is not main's copy"
              done
              echo '{}' >"$TMPDIR/store/m52.json"
              run snapshot
              [ "$(cat "$STUB_LOG")" = "snapshot --tools $t --archive-dir $TMPDIR/bnet --root $TMPDIR/store --m52 $TMPDIR/store/m52.json" ] ||
                fail "snapshot with m52.json: $(cat "$STUB_LOG")"
              run ahl
              [ "$(cat "$STUB_LOG")" = "ahl --tools $t --root $TMPDIR/store --state $TMPDIR/ahl --m52 $TMPDIR/store/m52.json" ] || fail "ahl: $(cat "$STUB_LOG")"
              # <store>/ahl-publish: only then are AHledger's batches published.
              touch "$TMPDIR/store/ahl-publish"
              run ahl
              [ "$(cat "$STUB_LOG")" = "ahl --tools $t --root $TMPDIR/store --state $TMPDIR/ahl --m52 $TMPDIR/store/m52.json --publish" ] ||
                fail "ahl with ahl-publish: $(cat "$STUB_LOG")"
              run snapshot
              grep -q -- --publish "$STUB_LOG" && fail "the snapshot got --publish"
              rm "$TMPDIR/store/ahl-publish"
              # A main whose desk_collect.py writes no ahl-due: the snapshot run
              # starts AHledger itself (no run for 6 hours); a newer one does not.
              grep -q 'AHledger last ran over 6 hours ago' "$TMPDIR/out.txt" || fail "an older main's snapshot run did not start AHledger"
              mkdir -p "$TMPDIR/ahl"
              touch "$TMPDIR/ahl/last_run.txt"
              run snapshot
              grep -q 'AHledger last ran' "$TMPDIR/out.txt" && fail "AHledger started though it ran just now"
              # A stamp rewritten during the run: one more run.
              mkdir -p "$TMPDIR/refresh"
              printf 'import os, sys\nopen(os.environ["STUB_LOG"], "a").write(" ".join(sys.argv[1:]) + "\\n")\n# --ahl-every-h\nst = os.environ["WOW_DESK_COLLECT_REFRESH"] + "/snapshot"\nif not os.path.exists(st): open(st, "w").write("x")\n' >"$TMPDIR/src/forever/t52p/desk_collect.py"
              git -C "$TMPDIR/src" commit -qam stamp
              rm -f "$TMPDIR/ahl/last_run.txt"
              run snapshot
              [ "$(grep -c '^snapshot ' "$STUB_LOG")" = 2 ] || fail "a stamp changed during the run got no second run: $(cat "$STUB_LOG")"
              grep -q 'AHledger last ran' "$TMPDIR/out.txt" && fail "a main that writes ahl-due got the fallback start"
              run health
              [ "$(cat "$STUB_LOG")" = "health --root $TMPDIR/store --spool $TMPDIR/refresh/mail-spool --recipient-file $TMPDIR/refresh/recipient --archive-check on" ] ||
                fail "health: $(cat "$STUB_LOG")"
              rc=0; ${script} other >/dev/null 2>&1 || rc=$?
              [ "$rc" = 2 ] || fail "an unknown subcommand did not exit 2"
              touch "$out"
            '';
          # desk's view of the two pages (hosts/desk/home/wow-view.nix): a
          # long-running user service with no root, on loopback and the
          # tailnet address only, with no firewall port opened; and its
          # script run on a scratch repo with a stub server.
          wow-view-unit =
            let
              lib = nixpkgs.lib;
              c = self.nixosConfigurations.desk.config;
              hm = c.home-manager.users.n8;
              svc = hm.xdg.configFile."systemd/user/wow-view.service".source;
              script = lib.head (lib.splitString " " (lib.head (lib.toList hm.systemd.user.services.wow-view.Service.ExecStart)));
              fw = c.networking.firewall;
              ports = fw.allowedTCPPorts ++ lib.concatMap (i: i.allowedTCPPorts or [ ]) (lib.attrValues fw.interfaces);
            in
            pkgs.runCommand "wow-view-unit" { nativeBuildInputs = [ pkgs.git ]; } ''
              fail() { echo "wow-view: $*" >&2; cat "$TMPDIR/out.txt" >&2 2>/dev/null || true; exit 1; }
              grep -qx 'NoNewPrivileges=true' ${svc} || fail "NoNewPrivileges is not set"
              grep -qx 'Type=simple' ${svc} || fail "not a simple service"
              grep -qx 'Restart=on-failure' ${svc} || fail "not restarted on failure"
              grep -qx 'WantedBy=default.target' ${svc} || fail "not started at login"
              ${lib.optionalString (builtins.elem 8752 ports) "fail 'the firewall opens 8752'"}

              export HOME=$TMPDIR/home
              export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
              export WOW_VIEW_STATE=$TMPDIR/own WOW_VIEW_REPO=$TMPDIR/repo WOW_VIEW_STORE=$TMPDIR/store WOW_VIEW_IP=100.64.0.1 WOW_VIEW_LOCAL=127.0.0.2
              export STUB_LOG=$TMPDIR/log
              mkdir -p "$HOME" "$TMPDIR/src/forever/t52p/serve/test" "$TMPDIR/src/forever/t52p/dash"
              cd "$TMPDIR/src"
              printf 'import os, sys\n# "--local"\nopen(os.environ["STUB_LOG"], "a").write(" ".join(sys.argv[1:]) + "\\n")\n' >forever/t52p/serve/wow_view.py
              echo '// shim' >forever/t52p/serve/claude_shim.js
              echo 'x' >forever/t52p/serve/test/fixture.json
              echo '<div></div>' >forever/t52p/dash/index.html
              git init -q -b main
              git add -A
              git commit -qm src
              git clone -q "$TMPDIR/src" "$TMPDIR/repo"
              cd "$TMPDIR"
              ${script} >"$TMPDIR/out.txt" 2>&1 || fail "the script failed"
              o=$TMPDIR/own/serve s=$TMPDIR/store
              [ "$(cat "$STUB_LOG")" = "--root $s --tracker $s/pages/tracker.html --deals-html $o/deals-index.html --port 8752 --bind 127.0.0.1,127.0.0.2,100.64.0.1 --local 127.0.0.2 --allow-file $s/view_allow.txt" ] ||
                fail "wow_view.py arguments: $(cat "$STUB_LOG")"
              [ -f "$o/claude_shim.js" ] && [ ! -e "$o/test" ] && [ ! -e "$o/fixture.json" ] || fail "serve/ was not copied as its own files only"
              [ -e "$s/view_allow.txt" ] || fail "no allow file"
              touch "$out"
            '';
          # desk's mail spool (hosts/desk/wow-mail-spool.nix): the sender run
          # on a scratch spool, and the system units as rendered: the path
          # unit watches the spool the desk refresh writes, which is n8's and
          # nobody else's, and the sender runs as root (msmtp's password).
          wow-mail-spool-test = pkgs.callPackage ./tests/wow-mail-spool.test.nix { };
          # desk's daily copy of the sessions' store
          # (hosts/desk/principal-store-backup.nix), run on a scratch home.
          principal-store-backup-test = pkgs.callPackage ./tests/principal-store-backup.test.nix { };
          # Its offsite copy at a close (hosts/desk/principal-store-close.nix):
          # the module in a VM, and the unit as desk renders it, with the
          # numbers the VM shortens and the options taken by reference.
          principal-store-close-test = pkgs.callPackage ./tests/principal-store-close.test.nix { };
          principal-store-close-unit =
            let
              lib = nixpkgs.lib;
              c = self.nixosConfigurations.desk.config;
              nightly = c.services.restic.backups.media;
              close = c.services.restic.backups.principal-close;
              s = c.systemd.services.restic-backups-principal-close;
              ok = lib.all (x: x) [
                (close.repository == nightly.repository && close.passwordFile == nightly.passwordFile)
                # Another key, or it would reach the nightly repository.
                (close.extraOptions != nightly.extraOptions)
                (map (lib.replaceStrings [ "-close " ] [ " " ]) close.extraOptions == nightly.extraOptions)
                (close.timerConfig == null && close.pruneOpts == [ ])
                (s.serviceConfig.Restart == "on-failure" && s.serviceConfig.RestartSec == "10min")
                (s.serviceConfig.TimeoutStartSec == "15min")
                (s.startLimitBurst == 4 && s.startLimitIntervalSec == 7200)
              ];
            in
            assert lib.assertMsg ok "principal-store-close: the unit is not as designed";
            pkgs.runCommand "principal-store-close-unit" { } ''touch "$out"'';
          wow-mail-spool-unit =
            let
              lib = nixpkgs.lib;
              c = self.nixosConfigurations.desk.config;
              spool = "${c.users.users.n8.home}/.local/state/wow-desk-refresh/mail-spool";
              unitFile = n: "${c.systemd.units.${n}.unit}/${n}";
              hmSpool = "${c.home-manager.users.n8.xdg.stateHome}/wow-desk-refresh/mail-spool";
            in
            pkgs.runCommand "wow-mail-spool-unit" { } ''
              fail() { echo "wow-mail-spool: $*" >&2; exit 1; }
              [ ${lib.escapeShellArg hmSpool} = ${lib.escapeShellArg spool} ] || fail "the spool is not under the desk refresh's state dir"
              grep -qxF 'PathExistsGlob=${spool}/[!.]*.eml' ${unitFile "wow-mail-spool.path"} || fail "the path unit does not watch the spool's ready files"
              for p in PrivateDevices ProtectKernelTunables ProtectControlGroups NoNewPrivileges; do
                grep -qx "$p=true" ${unitFile "wow-mail-spool.service"} || fail "the sender has no $p"
              done
              grep -qxF 'Unit=wow-mail-spool.service' ${unitFile "wow-mail-spool.path"} || fail "the path unit starts another unit"
              grep -q '^User=' ${unitFile "wow-mail-spool.service"} && fail "the sender does not run as root"
              grep -qx 'ExecStart=/nix/store/[^ ]*/bin/wow-mail-spool-send' ${unitFile "wow-mail-spool.service"} ||
                fail "the sender is started with arguments"
              grep -q '^OnUnitInactiveSec=' ${unitFile "wow-mail-spool.timer"} || fail "no retry timer"
              ${lib.optionalString (!(builtins.elem "d ${spool} 0700 n8 users -" c.systemd.tmpfiles.rules)) ''
                fail "the spool is not made 0700 n8:users by tmpfiles"
              ''}
              ${lib.optionalString (!(builtins.elem "d ${spool}/failed 0700 n8 users -" c.systemd.tmpfiles.rules)) ''
                fail "the spool's failed/ is not made 0700 n8:users, with no cleanup, by tmpfiles"
              ''}
              touch "$out"
            '';
          # Zellij, as desk configures it. The shell integrations must stay
          # off (modules/home/zellij.nix). `setup --check` exits 0 whatever it
          # finds, but the config is loaded first, and a config.kdl that does
          # not parse fails there.
          zellij-config =
            let
              lib = nixpkgs.lib;
              hm = self.nixosConfigurations.desk.config.home-manager.users.n8;
              z = hm.programs.zellij;
              on = builtins.filter (n: z.${n})
                [ "enableZshIntegration" "enableBashIntegration" "enableFishIntegration" ];
            in
            pkgs.runCommand "zellij-config" { } ''
              ${lib.optionalString (on != [ ]) ''
                echo "zellij shell integrations are on: ${toString on}" >&2
                exit 1
              ''}
              export HOME=$TMPDIR
              ${z.package}/bin/zellij \
                --config ${hm.xdg.configFile."zellij/config.kdl".source} setup --check
              touch "$out"
            '';
          niri-config =pkgs.runCommand "niri-config-valid" { } ''
            ${self.nixosConfigurations.desk.config.programs.niri.package}/bin/niri validate -c ${./hosts/desk/home/niri.kdl}
            touch "$out"
          '';
          # desk's Quickshell config (the panel and the notification daemon),
          # loaded by the Quickshell that will run it. A QML error otherwise
          # shows only after a switch, as no notifications at all. Quickshell
          # has no validate mode and its windows need a layer-shell
          # compositor, so it runs against a headless sway.
          quickshell-config = pkgs.runCommand "quickshell-config-loads" { } ''
            export HOME=$TMPDIR XDG_RUNTIME_DIR=$TMPDIR/run
            mkdir -m 700 "$XDG_RUNTIME_DIR"
            export WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1
            echo "" > sway.conf
            ${pkgs.sway-unwrapped}/bin/sway -c sway.conf > sway.log 2>&1 &
            for _ in $(seq 100); do
              [ -S "$XDG_RUNTIME_DIR/wayland-1" ] && break
              sleep 0.1
            done
            WAYLAND_DISPLAY=wayland-1 timeout 10 \
              ${pkgs.quickshell}/bin/qs -p ${./hosts/desk/home/quickshell} > qs.log 2>&1 || true
            kill %1 || true
            cat qs.log
            grep -q "Configuration Loaded" qs.log
            # An if, not `! grep`: set -e ignores a command negated with `!`,
            # so that form never failed the build. A binding that throws still
            # logs "Configuration Loaded", so this is the line that catches it.
            if grep -E "Failed to load configuration|TypeError|ReferenceError" qs.log; then
              echo "quickshell-config: QML errors in qs.log" >&2
              exit 1
            fi
            touch "$out"
          '';
        }
      );
    };
}

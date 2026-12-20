# Steam on the host, for native and Proton titles. Its library is the
# default, ~/.local/share/Steam on the root: enough room for now (decided
# 2026-09-26, replacing the /srv/games subvolume the plan had). Windows' own
# library stays on C:.
#
# It runs under xwayland-satellite (desktop.nix), and its tray icon shows in
# the Quickshell panel (Mod+Shift+N) while it runs.
#
# Battle.net's prefixes and WoW are on /srv/games instead (2026-10-16): WoW
# Forever wants 128 GB, more than the root has free.
#
# Unfree: steam and steam-unwrapped are allowed by name in flake.nix's
# unfreePredicate. A second allowUnfreePredicate here would silently replace
# that one (or be replaced by it), not add to it.

{ config, lib, pkgs, ... }:

let
  # TSM's price data: the TradeSkillMaster addon reads it from
  # TradeSkillMaster_AppHelper/AppData.lua, which only the TSM Desktop App
  # writes. This is TSM's official Linux app, their Electron AppImage
  # (2026-11-17). It replaces the unofficial Linux port, whose use TSM's terms
  # forbid and which TSM had started disabling accounts for. The official app
  # supports WoW Forever; the port did not before 2.0. It signs in through
  # TSM's browser login, and it installs and updates the TSM addons itself.
  # Set by hand once, in its own window: the sign-in, the realms (Classic Era
  # and Forever), and the WoW folder, /srv/games/wow, if it does not find it.
  #
  # The download link (desktop-backend.tradeskillmaster.com/app-downloads/linux)
  # redirects to a file per version, pinned here. A bump is a deliberate edit:
  # the new version from that redirect, and its hash.
  tsm-app = let
    pname = "tradeskillmaster";
    version = "1.0.14";
    src = pkgs.fetchurl {
      url = "https://tsm-desktop-app-builds-production.nyc3.cdn.digitaloceanspaces.com/versions/${version}/TradeSkillMaster.AppImage";
      hash = "sha256-t8WPpGzP3twpjDfv/rUHopej00Srh6ab7VJaRRldpog=";
    };
    contents = pkgs.appimageTools.extract { inherit pname version src; };
  in pkgs.appimageTools.wrapType2 {
    inherit pname version src;
    extraInstallCommands = ''
      install -Dm444 ${contents}/TradeSkillMaster.desktop $out/share/applications/tradeskillmaster.desktop
      substituteInPlace $out/share/applications/tradeskillmaster.desktop \
        --replace-fail 'Exec=AppRun --no-sandbox' 'Exec=${pname}'
      install -Dm444 ${contents}/tradeskillmaster.png $out/share/pixmaps/tradeskillmaster.png
    '';
  };

  # Battle.net (WoW Classic and the rest of Blizzard's games) under Proton,
  # outside Steam: umu-launcher runs GE-Proton the way Steam would. The first
  # run downloads Blizzard's installer and runs it; every run after starts the
  # launcher, and the games install from there. GE-Proton comes from nixpkgs,
  # so umu downloads no Proton of its own and the flake bump updates it.
  #
  # One Battle.net per account, so both can play at once — multiboxing
  # (2026-10-27). `battlenet --account <label>` runs that account's in a
  # prefix of its own, /srv/games/battlenet-<label>, as the user service
  # battlenet-<label>.service. Battle.net remembers one sign-in per prefix,
  # and one prefix runs one Battle.net, so a prefix each is what lets two run
  # side by side; it replaces swapping one prefix's Battle.net state between
  # accounts (2026-10-20 to 2026-10-27), which had to stop Battle.net, and the
  # games with it, to switch. Battle.net's local ports are random, so two do
  # not collide.
  #
  # The games are shared, not installed twice: WoW is /srv/games/wow, and each
  # prefix's Program Files (x86)/World of Warcraft links to it, so Battle.net
  # sees it where it installed it. The link is made before Proton creates a
  # new prefix, and a new prefix's Battle.net does not know the game is there
  # until told: "Locate the game" in it, with no WoW running. Both Battle.nets
  # update the one folder, so after a patch let one finish before starting
  # the other. WTF/Config.wtf (window size and position, the last account) is
  # shared too, as on Windows.
  #
  # A new prefix starts with Battle.net's config naming only the account's
  # address, which brings up the sign-in page with it filled in. The addresses
  # are not in this repo: ~/.config/battlenet/accounts maps labels to them,
  # one `<label> <email>` per line.
  #
  # Each runs as its own user service, not under whatever started it:
  # Battle.net's own cgroup, and its output in the journal, which keeps past
  # sessions across boots — `journalctl --user -u battlenet-<label>`, `-b -1`
  # for the boot before. Proton silences Wine and the D3D layers unless told
  # otherwise; set here to errors and warnings, not PROTON_LOG's full trace
  # (gigabytes per evening). WoW rewrites its Logs on every start, so each time
  # an account's game exits its Logs and Errors are copied to
  # ~/.local/state/battlenet/wow/<time>-<label><flavor>, the last 30 kept.
  #
  # Label (the --account argument and the prefix and unit names) and the
  # account's name.
  accounts = {
    nate = "Nate";
    lindsey = "Lindsey";
  };
  # `battlenet-close-wow <display> <cgroup>`: asks the WoW windows on an X
  # display whose processes are in a cgroup (one account's battlenet unit)
  # to close, the way a window's close button does. Under Proton each
  # window's _NET_WM_PID is the Wine process's own pid, so its cgroup tells
  # whose it is, even with both accounts' windows on one display.
  closeWow = pkgs.writers.writePython3Bin "battlenet-close-wow" {
    libraries = [ pkgs.python3Packages.xlib ];
  } ''
    import sys
    from Xlib import X, display
    from Xlib.protocol import event

    disp, cgroup = sys.argv[1], sys.argv[2]
    d = display.Display(disp)
    PID = d.intern_atom("_NET_WM_PID")
    NAME = d.intern_atom("_NET_WM_NAME")
    UTF8 = d.intern_atom("UTF8_STRING")
    PROTOCOLS = d.intern_atom("WM_PROTOCOLS")
    DELETE = d.intern_atom("WM_DELETE_WINDOW")


    def cgroup_of(pid):
        try:
            with open(f"/proc/{pid}/cgroup") as f:
                return f.read().strip().split("::")[-1]
        except OSError:
            return None


    def walk(w):
        try:
            children = w.query_tree().children
        except Exception:
            return
        for c in children:
            try:
                pid = c.get_full_property(PID, X.AnyPropertyType)
                name = c.get_full_property(NAME, UTF8)
                if pid and name and name.value.decode() == "World of Warcraft" \
                        and cgroup_of(pid.value[0]) == cgroup:
                    ev = event.ClientMessage(
                        window=c, client_type=PROTOCOLS,
                        data=(32, [DELETE, X.CurrentTime, 0, 0, 0]))
                    c.send_event(ev)
                    print(f"battlenet-close-wow: asked {hex(c.id)} to close")
            except Exception:
                pass
            walk(c)


    walk(d.screen().root)
    d.sync()
  '';
  battlenet = pkgs.writeShellApplication {
    name = "battlenet";
    runtimeInputs = [ pkgs.umu-launcher pkgs.curl pkgs.coreutils pkgs.util-linux pkgs.procps pkgs.systemd pkgs.jq pkgs.gawk pkgs.gnused pkgs.gnugrep ];
    text = ''
      if [ "''${1:-}" != "--account" ] || [ -z "''${2:-}" ]; then
        echo "usage: battlenet --account <label> [--close | launcher arguments]" >&2
        exit 2
      fi
      account=$2
      shift 2
      unit="battlenet-$account"

      # Closes this account's Battle.net, wherever it is: its WoW first, as
      # its window's close button would (battlenet-close-wow:
      # WM_DELETE_WINDOW to the windows of the unit's processes), so that it
      # saves what a quit saves, the addons' SavedVariables and Config.wtf,
      # and the unit's watcher copies its logs and starts the history
      # services. Then the unit, Battle.net with it; and a WoW that has not
      # closed in 30 s goes with it, unsaved.
      close_unit() {
        local unit_env cg display
        systemctl --user is-active -q "$unit.service" || return 0
        unit_env=$(systemctl --user show -P Environment "$unit.service" | tr ' ' '\n')
        cg=$(systemctl --user show -P ControlGroup "$unit.service")
        if [ -n "$cg" ] && pgrep -i --cgroup "$cg" '^wow[a-z]*\.exe$' >/dev/null; then
          display=$(sed -n 's/^DISPLAY=//p' <<<"$unit_env" | head -n1)
          if [ -z "$display" ]; then
            display=$(systemctl --user show-environment | sed -n 's/^DISPLAY=//p')
          fi
          ${lib.getExe closeWow} "$display" "$cg" \
            || echo "battlenet: could not ask $account's WoW to close on display '$display'" >&2
          for _ in $(seq 60); do
            pgrep -i --cgroup "$cg" '^wow[a-z]*\.exe$' >/dev/null || break
            sleep 0.5
          done
          if pgrep -i --cgroup "$cg" '^wow[a-z]*\.exe$' >/dev/null; then
            echo "battlenet: $account's WoW did not close; stopping it unsaved" >&2
          else
            # The watcher looks every 5 s, then copies the logs.
            sleep 8
          fi
        fi
        systemctl --user stop "$unit.service" || true
        for _ in $(seq 60); do
          case $(systemctl --user show -P ActiveState "$unit.service") in
            active | activating | deactivating | reloading) sleep 0.5 ;;
            *) break ;;
          esac
        done
      }

      # `battlenet --account <label> --close`: close it, and start nothing.
      if [ "''${1:-}" = "--close" ]; then
        close_unit
        exit 0
      fi

      if [ -z "''${BATTLENET_UNIT:-}" ]; then
        # One account plays on one screen at a time, and the last start
        # wins (2026-12-02): an account's Battle.net running on the other
        # screen, desk's or the headless second seat's (moonlight-seat.nix),
        # is closed there (close_unit) and opens here instead. The screen is
        # the BATTLENET_SEAT its unit was started with, none for desk's.
        if systemctl --user is-active -q "$unit.service"; then
          running_seat=$(systemctl --user show -P Environment "$unit.service" \
            | tr ' ' '\n' | sed -n 's/^BATTLENET_SEAT=//p' | head -n1)
          if [ "$running_seat" != "''${BATTLENET_SEAT:-}" ]; then
            echo "battlenet: $account is on ''${running_seat:-desk}'s screen; closing it there for ''${BATTLENET_SEAT:-desk}'s" >&2
            close_unit
          fi
        fi

        # A Battle.net just closed leaves its unit active for ten seconds or
        # so while Wine shuts down; started again in that time (2026-11-27),
        # it was taken for one still running and nothing opened. So with no
        # Battle.net process left in the unit, wait for the unit to stop.
        if systemctl --user is-active -q "$unit.service"; then
          cg=$(systemctl --user show -P ControlGroup "$unit.service")
          # By command line: Battle.net.exe's process name is its
          # Chromium's, CrBrowserMain (2026-12-02).
          if ! pgrep -f --cgroup "$cg" 'Battle\.net\.exe' >/dev/null; then
            for _ in $(seq 60); do
              systemctl --user is-active -q "$unit.service" || break
              sleep 0.5
            done
          fi
        fi
        if systemctl --user is-active -q "$unit.service"; then
          echo "battlenet: $account already running (journalctl --user -fu $unit)" >&2
          exit 0
        fi
        # Started for the headless second seat (moonlight-seat.nix, which
        # sets BATTLENET_SEAT): that seat's display and sound output, which
        # the user manager does not have. Any other start gets the user
        # manager's, niri's, whatever the shell it was run from has.
        setenv=()
        if [ -n "''${BATTLENET_SEAT:-}" ]; then
          for v in BATTLENET_SEAT BATTLENET_WOW_WINDOW DISPLAY WAYLAND_DISPLAY PULSE_SINK PULSE_PROP; do
            setenv+=("--setenv=$v=''${!v:-}")
          done
        fi
        exec systemd-run --user --quiet --collect --unit="$unit" \
          --description="Battle.net ($account)" --setenv=BATTLENET_UNIT=1 \
          "''${setenv[@]}" "$0" --account "$account" "$@"
      fi

      # Unmounted, /srv/games is a directory on the root: a fresh install
      # there would fill the root, not find the games.
      if ! mountpoint -q /srv/games; then
        echo "battlenet: /srv/games is not mounted" >&2
        exit 1
      fi
      export WINEPREFIX="/srv/games/battlenet-$account"
      export PROTONPATH="${pkgs.proton-ge-bin.steamcompattool}"
      export GAMEID=umu-battlenet
      export WINEDEBUG=+timestamp,fixme-all
      export DXVK_LOG_LEVEL=warn DXVK_LOG_PATH=none
      export VKD3D_DEBUG=err VKD3D_SHADER_DEBUG=none
      launcher="$WINEPREFIX/drive_c/Program Files (x86)/Battle.net/Battle.net Launcher.exe"
      wow_shared=/srv/games/wow
      wow="$WINEPREFIX/drive_c/Program Files (x86)/World of Warcraft"
      config="$WINEPREFIX/drive_c/users/steamuser/AppData/Roaming/Battle.net/Battle.net.config"
      saved="''${XDG_STATE_HOME:-$HOME/.local/state}/battlenet/wow"

      mkdir -p "$wow_shared"
      if [ ! -L "$wow" ]; then
        if [ -e "$wow" ]; then
          echo "battlenet: $wow is not a link to $wow_shared" >&2
          exit 1
        fi
        mkdir -p "$(dirname "$wow")"
        ln -s "$wow_shared" "$wow"
      fi

      if [ ! -e "$config" ]; then
        accounts="''${XDG_CONFIG_HOME:-$HOME/.config}/battlenet/accounts"
        email=$(awk -v l="$account" '$1 == l { print $2; exit }' "$accounts" 2>/dev/null || true)
        if [ -z "$email" ]; then
          echo "battlenet: no account '$account' in $accounts" >&2
          exit 1
        fi
        mkdir -p "$(dirname "$config")"
        jq -n --arg a "$email" '{Client: {SavedAccountNames: $a, RememberAccountName: "true", AutoLogin: "true"}}' \
          > "$config"
      fi

      save_wow_logs() {
        stamp=$(date +%F_%H%M%S)
        for flavor in "$wow"/_*_; do
          [ -d "$flavor/Logs" ] || continue
          dest="$saved/$stamp-$account$(basename "$flavor")"
          mkdir -p "$dest"
          cp -a "$flavor/Logs" "$dest/"
          if [ -d "$flavor/Errors" ]; then cp -a "$flavor/Errors" "$dest/"; fi
          echo "battlenet: WoW exited, logs saved to $dest"
        done
        find "$saved" -mindepth 1 -maxdepth 1 -type d | sort | head -n -30 \
          | xargs -r -d '\n' rm -rf
      }

      # WoW reasserts its window size when it is focused, keeping the tile's
      # width and the shape of GxWindowedResolution, the size it last
      # recorded. Once that was ultrawide (3395x1406, 2026-11-11), every
      # focus change made the half-screen tile 1707x707. So the shape is put
      # back to the multibox tile (multibox-layout.nix), 1708x1424, whenever
      # no WoW is running: WoW reads Config.wtf at start and writes it at exit.
      pin_wow_window() {
        local f
        for f in "$wow_shared"/_*_/WTF/Config.wtf; do
          [ -f "$f" ] || continue
          grep -qx 'SET GxWindowedResolution "1708x1424"' "$f" && continue
          if grep -q '^SET GxWindowedResolution ' "$f"; then
            sed -i 's/^SET GxWindowedResolution .*/SET GxWindowedResolution "1708x1424"/' "$f"
          else
            echo 'SET GxWindowedResolution "1708x1424"' >>"$f"
          fi
        done
      }

      # The second seat's WoW (moonlight-seat.nix) gets a Config.wtf of its
      # own, one per BATTLENET_SEAT, so that its window settings and desk's
      # 1708x1424 tile do not overwrite each other: WoW's `-config <file>`
      # reads and writes that file in WTF/ instead. It starts as a copy of
      # the shared one, and its window is set at every start: windowed
      # fullscreen for one account on the seat, or the size of its half of
      # the screen for both (BATTLENET_WOW_WINDOW). A window of any other
      # size there fights the sway over it and loses the clicks
      # (2026-12-02). Battle.net passes the argument from
      # its own config, per game (wowf, WoW Forever; wow_classic_era), which
      # this prefix's Battle.net reads at start and both seats share; so it
      # is set on every start for the seat, and taken out again on every
      # other start. Battle.net rewrites the file when it exits, and is not
      # running here: one per account, and this is the account's unit.
      seat_args=""
      if [ -n "''${BATTLENET_SEAT:-}" ]; then
        seat_wtf="Config-$BATTLENET_SEAT.wtf"
        seat_args="-config $seat_wtf"
        set_cvar() { # <file> <name> <value>
          # WoW writes some names capitalised differently (GxMaximize).
          if grep -qi "^SET $2 " "$1"; then
            sed -i "s/^SET $2 .*/SET $2 \"$3\"/I" "$1"
          else
            echo "SET $2 \"$3\"" >>"$1"
          fi
        }
        for wtf in "$wow_shared"/_*_/WTF; do
          [ -f "$wtf/Config.wtf" ] || continue
          [ -f "$wtf/$seat_wtf" ] || cp "$wtf/Config.wtf" "$wtf/$seat_wtf"
          # BATTLENET_WOW_WINDOW, a window of that size, for a seat whose
          # WoWs share the screen; otherwise windowed fullscreen.
          if [ -n "''${BATTLENET_WOW_WINDOW:-}" ]; then
            set_cvar "$wtf/$seat_wtf" gxMaximize 0
            set_cvar "$wtf/$seat_wtf" GxWindowedResolution "$BATTLENET_WOW_WINDOW"
          else
            set_cvar "$wtf/$seat_wtf" gxMaximize 1
          fi
        done
      fi
      if [ -e "$config" ]; then
        jq --arg args "$seat_args" '
          reduce ("wowf", "wow_classic_era") as $g (.;
            if $args != "" then .Games[$g].AdditionalLaunchArguments = $args
            elif ((.Games[$g].AdditionalLaunchArguments? // "") | startswith("-config Config-"))
            then del(.Games[$g].AdditionalLaunchArguments)
            else . end)' "$config" >"$config.new" && mv "$config.new" "$config"
      fi

      if [ -e "$launcher" ]; then
        # The TSM app beside the launcher, in the same unit, so it stops when
        # this Battle.net does. Unless one is already open, from the app menu
        # or the other account's, or this is the second seat's, whose
        # player has no use for it on their screen.
        if [ -z "''${BATTLENET_SEAT:-}" ] \
          && ! pgrep -u "$(id -u)" -f '/tradeskillmaster( |$)' >/dev/null; then
          ${pkgs.lib.getExe tsm-app} &
        fi
        # By process name, any case, Wow.exe, WoWClassic.exe, …, in this
        # unit's cgroup only: the other account's game is not this one's.
        cgroup=$(sed -n 's/^0:://p' /proc/self/cgroup)
        (
          running=0
          while sleep 5; do
            if pgrep -i --cgroup "$cgroup" '^wow[a-z]*\.exe$' >/dev/null; then
              running=1
            elif [ "$running" = 1 ]; then
              save_wow_logs || true
              # Auctionator's scans, saved on the way out (tsm-history.nix).
              systemctl --user start --no-block auctionator-history.service || true
              # ForeverPlanLog's scans, before the addon's ring drops one.
              systemctl --user start --no-block fpl-history.service || true
              running=0
            fi
            # Any account's game, not just this unit's: one shared Config.wtf.
            if ! pgrep -i '^wow[a-z]*\.exe$' >/dev/null; then
              pin_wow_window || true
            fi
          done
        ) &
        watcher=$!
        trap 'kill "$watcher" 2>/dev/null || true' EXIT
        umu-run "$launcher" "$@"
        exit
      fi

      # In the prefix, not /tmp: umu's sandbox has a /tmp of its own.
      setup="$WINEPREFIX/setup"
      mkdir -p "$setup"
      trap 'rm -rf "$setup"' EXIT
      curl -fL -o "$setup/Battle.net-Setup.exe" \
        'https://downloader.battle.net/download/getInstaller?os=win&installer=Battle.net-Setup.exe'
      umu-run "$setup/Battle.net-Setup.exe" --lang=enUS
    '';
  };
  # Mod+D's "Battle.net (all)" runs `battlenet-all`: every account's
  # Battle.net (an account already running on desk's screen is left as it
  # is; one on the second seat's is brought over), and
  # their windows stacked in one niri column, on the workspace of the first
  # to open. It waits for the windows, up to two minutes, and is done once
  # they have stayed in one column for a few seconds: a Battle.net that opens
  # its sign-in page first and then its main window is caught. A window
  # Battle.net opens after that, from restarting itself, say, is not moved.
  #
  # Every window of every Battle.net and game has the app_id
  # steam_app_battlenet (multibox-layout.nix); the launchers are the ones
  # titled "Battle.net". Which window is which account does not matter here.
  battlenetAll = pkgs.writeShellApplication {
    name = "battlenet-all";
    runtimeInputs = [ battlenet pkgs.niri pkgs.jq pkgs.coreutils ];
    text = ''
      accounts=(${lib.concatStringsSep " " (lib.attrNames accounts)})
      for a in "''${accounts[@]}"; do
        battlenet --account "$a"
      done

      act() { niri msg action "$@"; }
      # niri can apply an action after replying to it, so wait for the focus
      # before acting on the focused column.
      focus() {
        act focus-window --id "$1"
        for _ in $(seq 20); do
          [ "$(niri msg --json focused-window | jq '.id')" = "$1" ] && return
          sleep 0.05
        done
      }

      launchers() {
        niri msg --json windows | jq -c '
          [.[] | select(.app_id == "steam_app_battlenet" and .title == "Battle.net")]
          | sort_by(.id)
          | map({id, ws: .workspace_id, col: .layout.pos_in_scrolling_layout[0]})'
      }

      # The rest each into the first one's column, below it: next to it
      # first, then consumed leftwards into it.
      arrange() {
        local w=$1 first ws idx n i id col first_col
        first=$(jq '.[0].id' <<<"$w")
        ws=$(jq '.[0].ws' <<<"$w")
        idx=$(niri msg --json workspaces | jq --argjson i "$ws" 'first(.[] | select(.id == $i)).idx')
        n=$(jq length <<<"$w")
        for ((i = 1; i < n; i++)); do
          id=$(jq --argjson i "$i" '.[$i].id' <<<"$w")
          if [ "$(jq --argjson i "$i" '.[$i].ws' <<<"$w")" != "$ws" ]; then
            act move-window-to-workspace --window-id "$id" --focus false "$idx"
            sleep 0.2
          fi
          focus "$id"
          act expel-window-from-column
          sleep 0.2
          read -r col first_col < <(niri msg --json windows | jq -r --argjson a "$id" --argjson f "$first" '
            [(first(.[] | select(.id == $a)) | .layout.pos_in_scrolling_layout[0]),
             (first(.[] | select(.id == $f)) | .layout.pos_in_scrolling_layout[0])] | @tsv')
          focus "$id"
          # Taking a column out from the left of the first shifts it left.
          if [ "$col" -lt "$first_col" ]; then
            act move-column-to-index "$first_col"
          else
            act move-column-to-index "$((first_col + 1))"
          fi
          act consume-or-expel-window-left --id "$id"
          sleep 0.2
        done
        for ((i = 0; i < n; i++)); do
          act reset-window-height --id "$(jq --argjson i "$i" '.[$i].id' <<<"$w")"
        done
        focus "$first"
      }

      settled=0
      for _ in $(seq 120); do
        w=$(launchers)
        if [ "$(jq length <<<"$w")" -ge "''${#accounts[@]}" ]; then
          if jq -e '(map(.ws) | unique | length) == 1 and (map(.col) | unique | length) == 1' <<<"$w" >/dev/null; then
            settled=$((settled + 1))
            [ "$settled" -ge 5 ] && exit 0
          else
            settled=0
            arrange "$w"
          fi
        fi
        sleep 1
      done
      echo "battlenet-all: the Battle.net windows did not end up in one column" >&2
      exit 1
    '';
  };
in
{
  # Also turns on 32-bit graphics drivers and Steam's controller udev rules.
  programs.steam.enable = true;
  # GE-Proton in Steam's compatibility tool list too, for non-Steam games.
  programs.steam.extraCompatPackages = [ pkgs.proton-ge-bin ];

  # Razer Tartarus V2 keypad (2026-12-01). Razer Synapse needs Windows kernel
  # drivers and does not run under Wine or Proton, so these stand in for it:
  # OpenRazer for its lighting (Polychromatic is the window for it), and
  # input-remapper for its keys and macros (input-remapper-gtk). The keypad
  # works as a plain keyboard without either, for binding its keys in game.
  hardware.openrazer.enable = true;
  hardware.openrazer.users = [ "n8" ];
  services.input-remapper.enable = true;
  # The service alone injects nothing: a preset set to autoload starts only
  # when something asks for it. Upstream's login entry does (stop-all, then
  # autoload), and niri runs XDG autostart; without it the Tartarus sent its
  # raw keys after a reboot (key 04 pressed 4 instead of keypad +).
  home-manager.users.n8.xdg.configFile."autostart/input-remapper-autoload.desktop".source =
    "${config.services.input-remapper.package}/share/applications/input-remapper-autoload.desktop";
  # The login entry runs only at login, so a restart of the service (a
  # rebuild, 2026-12-17) left the keys raw until the next login. Autoload
  # again whenever the service starts, as n8 so it reads n8's presets.
  # Type=dbus, so this runs once the control bus name is up; "-" keeps a
  # failure (no preset, no Tartarus) from failing the service.
  systemd.services.input-remapper.serviceConfig.ExecStartPost =
    "-${pkgs.util-linux}/bin/runuser -u n8 -- ${config.services.input-remapper.package}/bin/input-remapper-control --command autoload";
  # A rebuild never takes it down (2026-12-20): a changed unit was stopped
  # in the switch's stop step, the switch then hung in home-manager's
  # activation, never reached its start step, and the Tartarus keys went
  # dead in game. The running daemon keeps going until a reboot or a manual
  # restart (which the autoload above covers).
  systemd.services.input-remapper.restartIfChanged = false;

  # The subvolume under /srv/games (disko.nix), created on first boot of a
  # generation that has it, as nofail cannot stand in for a missing one:
  # a /srv/games declared before it existed is what dropped desk into
  # emergency mode on 2026-09-26. Early boot, before the mount, so no default
  # dependencies (they would order it after local-fs.target, which the mount
  # is before).
  systemd.services.srv-games-subvolume = {
    description = "Create the games subvolume on the media volume";
    requiredBy = [ "srv-games.mount" ];
    before = [ "srv-games.mount" ];
    requires = [ "dev-disk-by\\x2dpartlabel-disk\\x2dbulk\\x2dmedia.device" ];
    after = [ "dev-disk-by\\x2dpartlabel-disk\\x2dbulk\\x2dmedia.device" ];
    unitConfig.DefaultDependencies = false;
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      # The top-level mount below stays inside this unit.
      PrivateMounts = true;
    };
    path = [ pkgs.btrfs-progs pkgs.util-linux ];
    script = ''
      top=/run/srv-games-subvolume
      mkdir -p "$top"
      mount -o subvolid=5 /dev/disk/by-partlabel/disk-bulk-media "$top"
      if [ ! -e "$top/games" ]; then
        btrfs subvolume create "$top/games"
        chown n8:users "$top/games"
      fi
    '';
  };

  # Mod+D entries (the Quickshell launcher reads desktop entries): one for
  # all the accounts, and one for each.
  environment.systemPackages = [
    battlenet
    battlenetAll
    # Its desktop entry, for opening it without Battle.net.
    tsm-app
    pkgs.polychromatic
    (pkgs.makeDesktopItem {
      name = "battlenet";
      desktopName = "Battle.net (all)";
      comment = "Battle.net, one for each of ${lib.concatStringsSep " and " (lib.attrValues accounts)}";
      exec = "battlenet-all";
      icon = "applications-games";
      categories = [ "Game" ];
    })
  ]
  # And one per account, for playing one at desk while the other is played
  # from the second seat (moonlight-seat.nix). Either kind takes an account
  # off the second seat's screen if it is there.
  ++ lib.mapAttrsToList (label: name: pkgs.makeDesktopItem {
    name = "battlenet-${label}";
    desktopName = "Battle.net (${name})";
    comment = "${name}'s Battle.net, on desk's screen";
    exec = "battlenet --account ${label}";
    icon = "applications-games";
    categories = [ "Game" ];
  }) accounts;
}

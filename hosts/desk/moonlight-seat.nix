# A second seat for WoW, played over Moonlight while someone plays at desk
# (2026-12-02): two players at once, each with a screen, a keyboard and a
# mouse of their own. streaming.nix's Sunshine cannot do this: it streams
# niri's one screen and its input lands in niri's one focus, so a second
# player there would share the cursor with the first. (Uinput access: the
# uinput group, set in streaming.nix.)
#
# The seat is a headless sway, on no monitor, rendering on the RX 6600 XT,
# with its own Sunshine streaming only it:
#
#   Moonlight ──► sunshine-seat2 ──► its keyboard and mice (uinput) ──► udev:
#     ID_SEAT=seat-moonlight ──► seen by the headless sway's libinput, not
#     by niri's (seat0)
#   headless sway ──► wlr-screencopy ──► sunshine-seat2 ──► VA-API on the
#     dGPU ──► Moonlight
#   WoW (battlenet --account <label>, started from Moonlight) ──► the sway's
#     Xwayland, and PULSE_SINK=moonlight-seat2 ──► sunshine-seat2 ──► Moonlight
#
# What each piece is for:
#
# - The second Sunshine's devices must be told from the first's.
#   libvirtualhid makes the keyboard and mice as uinput devices with only a
#   name, "libvirtualhid Keyboard", "libvirtualhid Mouse" and "libvirtualhid
#   Mouse (Absolute)" (third-party/libvirtualhid/src/core/profiles.cpp and
#   src/platform/linux/uhid_backend.cpp; no phys, no uniq, seen on desk
#   2026-12-02). This Sunshine is built with "Moonlight seat2" for
#   "libvirtualhid" in those names, and in the touchscreen's, the
#   trackpad's and the pen's, and the udev rule matches that. Its
#   controllers keep their names, and would reach seat0 and the game at
#   desk, so they are off (controller = disabled): WoW on a Mac needs none.
#
# - Sound: on a stream's start Sunshine makes its own null sink the default
#   one (src/audio.cpp), which would take desk's sound away from the player
#   at desk and into the second player's stream. This one is built never to
#   change the default and to capture only `audio_sink`, moonlight-seat2, a
#   null sink of its own that the seat's games play into (PULSE_SINK). It
#   still makes Sunshine's own null sinks, and unloads them when it stops,
#   so they are renamed (sink-sunshine-seat2-*) to leave the first
#   Sunshine's alone. moonlight-seat2 is always there, at the lowest
#   priority: were the monitor's HDMI sound gone, desk's own sound could
#   fall back to it, and into the second player's stream.
#
# - The seat's streams are pinned there: PULSE_PROP marks the second
#   Sunshine's and the seat's games' streams node.dont-reconnect, and
#   pipewire-pulse refuses any client's move of such a stream
#   (module-protocol-pulse's do_move_stream). On 2026-12-20 a move "to the
#   default" (which pipewire-pulse records as target.node -1, follow the
#   default, forgetting PULSE_SINK) took the seat's WoW to desk's HDMI and
#   the second Sunshine's capture to HDMI's monitor, around the time the HDMI
#   sink was made again: each machine played both WoWs. The mover was not
#   found; with the property, none can.
#
# - libinput keeps to one seat: devices whose ID_SEAT is not its seat's are
#   skipped. niri's is seat0, from logind. The sway's comes from libseat's
#   noop backend, which opens devices itself and always names seat0; it is
#   built here to name $LIBSEAT_NOOP_SEAT instead, and the rule makes the
#   seat's devices n8's so it can open them, as no logind session covers a
#   seat that has no screen.
#
# - Its own state in ~/.config/sunshine-seat2/sunshine (CONFIGURATION_
#   DIRECTORY): a pairing, a certificate and a host id of its own, so
#   Moonlight lists it as a host apart from streaming.nix's. Its ports start
#   at 49984 (port 49989), off streaming.nix's 47984-48010; tailnet-only
#   like that one.
#
# Playing: at desk, start only your own account from Mod+D ("Battle.net
# (Nate)", not "(all)", which starts both). In Moonlight on the Mac, add
# the host `desk:49989` and pair it (README), then start the other
# account's entry, or "WoW (Lindsey and Nate)" for both side by side (with
# no one playing at desk). One account is one Battle.net, on one screen:
# starting it on either screen closes it on the other (battlenet,
# gaming.nix), and on the seat, starting it alone or with the other moves
# it between fullscreen and its half.
#
# Both WoWs share /srv/games/wow and its WTF/Config.wtf, as when
# multiboxing: graphics settings changed on one are what the other starts
# with next.

{ lib, pkgs, ... }:

let
  user = "n8";
  seat = "seat-moonlight";
  sink = "moonlight-seat2";
  # The names of the second Sunshine's input devices, which the udev rule
  # matches.
  devicePrefix = "Moonlight seat2";
  # The headless output, the size Moonlight should ask for: 16:10, the
  # MacBook Air's shape.
  width = 2560;
  height = 1600;
  mode = "${toString width}x${toString height}@60Hz";
  # Each WoW's window when both accounts play on the seat, side by side:
  # half the screen, which the sway gives each of two tiled windows with no
  # gaps and no borders.
  tileSize = "${toString (width / 2)}x${toString height}";
  dgpuRender = "/dev/dri/by-path/pci-0000:03:00.0-render";
  port = 49989;
  # The accounts that can be played from the second seat: the labels of
  # gaming.nix's `battlenet --account`, and their names.
  accounts = {
    lindsey = "Lindsey";
    nate = "Nate";
  };

  libseatNamedNoop = pkgs.seatd.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace libseat/backend/noop.c --replace-fail \
        'return "seat0";' \
        'const char *s = getenv("LIBSEAT_NOOP_SEAT"); return s && *s ? s : "seat0";'
    '';
  });
  sway = pkgs.sway-unwrapped.override {
    wlroots_0_20 = pkgs.wlroots_0_20.override { seatd = libseatNamedNoop; };
  };

  sunshine = pkgs.sunshine.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      substituteInPlace third-party/libvirtualhid/src/core/profiles.cpp \
        --replace-fail '"libvirtualhid Keyboard"' '"${devicePrefix} Keyboard"' \
        --replace-fail '"libvirtualhid Mouse"' '"${devicePrefix} Mouse"' \
        --replace-fail '"libvirtualhid Touchscreen"' '"${devicePrefix} Touchscreen"' \
        --replace-fail '"libvirtualhid Trackpad"' '"${devicePrefix} Trackpad"' \
        --replace-fail '"libvirtualhid Pen Tablet"' '"${devicePrefix} Pen Tablet"'
      substituteInPlace src/platform/linux/audio.cpp \
        --replace-fail '"sink-sunshine-stereo"' '"sink-sunshine-seat2-stereo"' \
        --replace-fail '"sink-sunshine-surround51"' '"sink-sunshine-seat2-surround51"' \
        --replace-fail '"sink-sunshine-surround71"' '"sink-sunshine-seat2-surround71"'
      substituteInPlace src/audio.cpp \
        --replace-fail \
          'if (ref->sink.null && (!config.flags[config_t::HOST_AUDIO] || sink->empty())) {' \
          'if (false) {' \
        --replace-fail \
          'ref->restore_sink = ref->sink.host != *sink;' \
          'ref->restore_sink = false;'
    '';
  });

  # The seat's windows, put where the entry that runs wants them, looked at
  # again every two seconds while it runs (`play` below). Only the windows
  # of the accounts it plays, told apart by the cgroup of the process each
  # belongs to: the sway knows an X window's process from the X server
  # (XRes), and under Proton that is the Wine process itself, in its
  # account's battlenet unit.
  #
  # - full: one account's WoW, fullscreen; its Battle.net window
  #   (floating, from the sway's config) put in the scratchpad, out of
  #   sight, while the WoW is up, and shown again when it is not, for its
  #   Play button.
  # - tile: each account its own half of the screen, by its place on the
  #   command line, left then right, tiled: the sway decides a tiled
  #   window's place and size, where a floating one may choose its own, and
  #   WoW centres its window (both WoWs at 640,11, one over the other,
  #   2026-12-02). A half holds the account's WoW, or before it is up its
  #   Battle.net window, which goes to the scratchpad when the WoW comes.
  #   With one half empty, a gap as wide as a half on that side keeps the
  #   other at exactly tileSize, which battlenet also sets in the
  #   Config.wtf: a WoW at any other size fights the sway over it and loses
  #   the clicks (2026-12-02). A window shown again does not keep the focus
  #   from the window that had it, the other player's WoW.
  arrange = pkgs.writers.writePython3 "moonlight-seat-arrange" {
    # The store path of swaymsg is longer than a line.
    flakeIgnore = [ "E501" "W503" ];
  } ''
    import json
    import subprocess
    import sys

    SWAYMSG = "${sway}/bin/swaymsg"
    WIDTH, HEIGHT = ${toString width}, ${toString height}
    mode, labels = sys.argv[1], sys.argv[2:]
    units = [f"battlenet-{label}.service" for label in labels]
    half = WIDTH // 2


    def unit_of(pid):
        try:
            with open(f"/proc/{pid}/cgroup") as f:
                name = f.read().strip().rsplit("/", 1)[-1]
        except OSError:
            return None
        return name if name in units else None


    tree = json.loads(subprocess.run(
        [SWAYMSG, "-t", "get_tree"],
        capture_output=True, check=True, text=True).stdout)
    wows, launchers = {}, {}
    focused = None


    def walk(node, hidden):
        global focused
        hidden = hidden or node.get("name") == "__i3_scratch"
        if node.get("window_properties") is not None:
            if node.get("focused"):
                focused = node["id"]
            unit = unit_of(node.get("pid"))
            if unit and node["name"] == "World of Warcraft":
                wows[unit] = (node, hidden)
            elif unit and node["name"] == "Battle.net":
                launchers.setdefault(unit, []).append((node, hidden))
        for child in node.get("nodes", []) + node.get("floating_nodes", []):
            walk(child, hidden)


    walk(tree, False)
    commands = []
    shown = False


    def con(node):
        return f"[con_id={node['id']}]"


    if mode == "full":
        for unit in units:
            if unit in wows and wows[unit][0]["fullscreen_mode"] == 0:
                commands.append(f"{con(wows[unit][0])} fullscreen enable")
            for node, hidden in launchers.get(unit, []):
                if unit in wows and not hidden:
                    commands.append(f"{con(node)} move scratchpad")
                elif unit not in wows and hidden:
                    commands.append(f"{con(node)} scratchpad show")
                    shown = True
    else:
        slots = []
        for unit in units:
            # Its WoW, else its first Battle.net window; any other of its
            # windows out of sight.
            mine = launchers.get(unit, [])
            node = None
            if unit in wows:
                node = wows[unit][0]
                if node["fullscreen_mode"] != 0:
                    commands.append(f"{con(node)} fullscreen disable")
                rest = mine
            elif mine:
                node, hidden = mine[0]
                if hidden:
                    commands.append(f"{con(node)} scratchpad show")
                    shown = True
                rest = mine[1:]
            else:
                rest = []
            for other, hidden in rest:
                if not hidden:
                    commands.append(f"{con(other)} move scratchpad")
            if node is not None and node["type"] == "floating_con":
                commands.append(f"{con(node)} floating disable")
            slots.append(node)
        left = slots[0]
        right = slots[1] if len(slots) > 1 else None
        gaps = (0, half) if right is None else (half, 0) if left is None else (0, 0)
        placed = all(
            node["type"] == "con" and node["fullscreen_mode"] == 0
            and (node["rect"]["x"], node["rect"]["width"]) == (x, half)
            for node, x in ((left, 0), (right, half)) if node is not None)
        if not placed:
            commands += [f"gaps left current set {gaps[0]}",
                         f"gaps right current set {gaps[1]}"]
        if left is not None and right is not None \
                and left["type"] == "con" and right["type"] == "con" \
                and left["rect"]["x"] > right["rect"]["x"]:
            commands.append(
                f"{con(left)} swap container with con_id {right['id']}")
    if shown and focused is not None:
        commands.append(f"[con_id={focused}] focus")
    if commands:
        subprocess.run([SWAYMSG, "; ".join(commands)], capture_output=True)
  '';

  # `play <full|tile> <label>...`, the command of each of the seat's
  # Moonlight entries: starts the accounts' Battle.nets on the seat, keeps
  # their windows arranged, and runs for as long as one of them is still
  # the seat's. Sunshine starts an app's command only when the app is not
  # already running, and ends the app when the command ends: with
  # Battle.net detached, starting the entry again after quitting Battle.net
  # only resumed, onto an empty screen (2026-12-02).
  #
  # Each mode is a screen of its own to battlenet (BATTLENET_SEAT
  # moonlight or moonlight-tile), with a Config.wtf of its own: an account
  # playing on the seat in the other mode is closed and started again in
  # this one, as one on desk's screen is. An account on the seat that the
  # entry does not play is closed (battlenet --close), so that none runs
  # unseen behind the fullscreen one. The accounts are started side by
  # side: each may first have a WoW to close elsewhere, up to half a
  # minute. And an account taken off the seat by desk's screen has a unit
  # of the same name again soon after, so the unit's seat is what is
  # watched, not only whether it runs.
  play = pkgs.writeShellScript "moonlight-seat-play" ''
    mode=$1
    shift
    if [ "$mode" = tile ]; then
      export BATTLENET_SEAT=moonlight-tile BATTLENET_WOW_WINDOW=${tileSize}
    else
      export BATTLENET_SEAT=moonlight
      unset BATTLENET_WOW_WINDOW
    fi
    systemctl=${pkgs.systemd}/bin/systemctl
    seat_of() {
      $systemctl --user is-active -q "battlenet-$1.service" \
        && $systemctl --user show -P Environment "battlenet-$1.service" \
          | ${pkgs.coreutils}/bin/tr ' ' '\n' \
          | ${pkgs.gnused}/bin/sed -n 's/^BATTLENET_SEAT=//p' | ${pkgs.coreutils}/bin/head -n1
    }
    for label in ${lib.concatStringsSep " " (lib.attrNames accounts)}; do
      case " $* " in *" $label "*) continue ;; esac
      case $(seat_of "$label") in
        moonlight*) /run/current-system/sw/bin/battlenet --account "$label" --close & ;;
      esac
    done
    for label in "$@"; do
      /run/current-system/sw/bin/battlenet --account "$label" &
    done
    wait
    sleep 2
    while :; do
      any=
      for label in "$@"; do
        if [ "$(seat_of "$label")" = "$BATTLENET_SEAT" ]; then any=1; fi
      done
      [ -n "$any" ] || break
      ${arrange} "$mode" "$@" || true
      sleep 2
    done
  '';
  apps = pkgs.writeText "sunshine-seat2-apps.json" (builtins.toJSON {
    env = { };
    apps = lib.mapAttrsToList (label: name: {
      name = "WoW (${name})";
      cmd = "${play} full ${label}";
      auto-detach = "false";
    }) accounts ++ [
      {
        name = "WoW (${lib.concatStringsSep " and " (lib.attrValues accounts)})";
        cmd = "${play} tile ${lib.concatStringsSep " " (lib.attrNames accounts)}";
        auto-detach = "false";
      }
    ];
  });

  sunshineConf = pkgs.writeText "sunshine-seat2.conf" ''
    sunshine_name = desk (second seat)
    port = ${toString port}
    capture = wlr
    encoder = vaapi
    adapter_name = ${dgpuRender}
    audio_sink = ${sink}
    file_apps = ${apps}
    system_tray = disabled
    controller = disabled
  '';

  # Run by the sway, so it has the sway's WAYLAND_DISPLAY and DISPLAY, as a
  # unit of its own that ends with the seat.
  #
  # A transient unit keeps the environment it was made with, and a restart
  # of it (Restart=on-failure) keeps that too. So each sway first stops and
  # waits out any sunshine-seat2 left from the sway before it, then makes
  # its own: on 2026-12-02 a switch started the seat and a restart replaced
  # it two seconds later, the first sway's Sunshine outlived it and kept
  # restarting on its dead display, the new sway's was refused for the name
  # ("already loaded"), and Moonlight got error 503 (no display) until the
  # unit was cleared by hand.
  startSunshine = pkgs.writeShellScript "sunshine-seat2-start" ''
    systemctl=${pkgs.systemd}/bin/systemctl
    $systemctl --user stop sunshine-seat2.service 2>/dev/null
    $systemctl --user reset-failed sunshine-seat2.service 2>/dev/null
    for _ in $(${pkgs.coreutils}/bin/seq 40); do
      [ "$($systemctl --user show -P LoadState sunshine-seat2.service)" = not-found ] && break
      ${pkgs.coreutils}/bin/sleep 0.25
    done
    exec ${pkgs.systemd}/bin/systemd-run --user --quiet --collect \
      --unit=sunshine-seat2 --description="Sunshine for the second seat" \
      -p BindsTo=moonlight-seat.service -p After=moonlight-seat.service \
      -p Restart=on-failure -p RestartSec=5s \
      --setenv=WAYLAND_DISPLAY="$WAYLAND_DISPLAY" --setenv=DISPLAY="$DISPLAY" \
      --setenv=SWAYSOCK="$SWAYSOCK" \
      --setenv=PULSE_SINK=${sink} --setenv=PULSE_PROP=node.dont-reconnect=true \
      --setenv=BATTLENET_SEAT=moonlight \
      --setenv=CONFIGURATION_DIRECTORY="$HOME/.config/sunshine-seat2" \
      --setenv=PATH=/run/current-system/sw/bin \
      ${sunshine}/bin/sunshine ${sunshineConf}
  '';

  swayConfig = pkgs.writeText "moonlight-seat-sway.conf" ''
    output HEADLESS-1 mode ${mode}
    default_border none
    default_floating_border none
    focus_follows_mouse no
    xwayland force
    for_window [title="^Battle.net$"] floating enable
    exec ${startSunshine}
  '';
in
{
  services.udev.extraRules = ''
    SUBSYSTEM=="input", ATTRS{name}=="${devicePrefix} *", ENV{ID_SEAT}="${seat}", OWNER="${user}", MODE="0600"
  '';

  services.pipewire.extraConfig.pipewire."90-moonlight-seat2" = {
    "context.objects" = [
      {
        factory = "adapter";
        args = {
          "factory.name" = "support.null-audio-sink";
          "node.name" = sink;
          "node.description" = "Second seat (Moonlight)";
          "media.class" = "Audio/Sink";
          "audio.position" = "FL,FR";
          "monitor.channel-volumes" = true;
          "priority.session" = 0;
          "priority.driver" = 0;
        };
      }
    ];
  };

  systemd.user.services.moonlight-seat = {
    description = "Headless sway, the second seat streamed by sunshine-seat2";
    wantedBy = [ "graphical-session.target" ];
    partOf = [ "graphical-session.target" ];
    after = [ "graphical-session.target" ];
    environment = {
      WLR_BACKENDS = "headless,libinput";
      WLR_RENDER_DRM_DEVICE = dgpuRender;
      LIBSEAT_BACKEND = "noop";
      LIBSEAT_NOOP_SEAT = seat;
      # It starts before sunshine-seat2 has made the seat's keyboard and
      # mouse, which wlroots would otherwise take for a failed start.
      WLR_LIBINPUT_NO_DEVICES = "1";
    };
    # sway runs `exec` lines through sh.
    path = [ pkgs.bash ];
    serviceConfig = {
      # niri's, from the user manager: this sway makes its own.
      UnsetEnvironment = [ "WAYLAND_DISPLAY" "DISPLAY" "NIRI_SOCKET" ];
      ExecStart = "${sway}/bin/sway -c ${swayConfig}";
      Restart = "on-failure";
      RestartSec = "5s";
    };
  };
}

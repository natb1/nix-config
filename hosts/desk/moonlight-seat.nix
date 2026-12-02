# A second seat for WoW, played over Moonlight while someone plays at desk
# (2026-12-02): two players at once, each with a screen, a keyboard and a
# mouse of their own. streaming.nix's Sunshine cannot do this: it streams
# niri's one screen and its input lands in niri's one focus, so a second
# player there would share the cursor with the first.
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
# account's entry. One account is one Battle.net, on one screen: starting
# it on either screen closes it on the other (battlenet, gaming.nix).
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
  mode = "2560x1600@60Hz";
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

  # An app runs for as long as its account's Battle.net does. Sunshine
  # starts an app's command only when the app is not already running, and
  # takes a detached one for running until it is quit in Moonlight: with
  # Battle.net detached, starting the entry again after quitting Battle.net
  # only resumed, onto an empty screen (2026-12-02). So the command waits on
  # the account's unit instead, and the app ends with it.
  play = pkgs.writeShellScript "moonlight-seat-play" ''
    /run/current-system/sw/bin/battlenet --account "$1"
    sleep 2
    # Until the unit is gone or is no longer this seat's: started from
    # desk's screen, battlenet closes this one and starts a unit of the same
    # name there, sooner than one look here to the next.
    while ${pkgs.systemd}/bin/systemctl --user is-active -q "battlenet-$1.service" \
      && ${pkgs.systemd}/bin/systemctl --user show -P Environment "battlenet-$1.service" \
        | ${pkgs.gnugrep}/bin/grep -qw "BATTLENET_SEAT=moonlight"; do
      sleep 5
    done
  '';
  apps = pkgs.writeText "sunshine-seat2-apps.json" (builtins.toJSON {
    env = { };
    apps = lib.mapAttrsToList (label: name: {
      name = "WoW (${name})";
      cmd = "${play} ${label}";
      auto-detach = "false";
    }) accounts;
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
  startSunshine = pkgs.writeShellScript "sunshine-seat2-start" ''
    exec ${pkgs.systemd}/bin/systemd-run --user --quiet --collect \
      --unit=sunshine-seat2 --description="Sunshine for the second seat" \
      -p BindsTo=moonlight-seat.service -p After=moonlight-seat.service \
      -p Restart=on-failure -p RestartSec=5s \
      --setenv=WAYLAND_DISPLAY="$WAYLAND_DISPLAY" --setenv=DISPLAY="$DISPLAY" \
      --setenv=PULSE_SINK=${sink} --setenv=BATTLENET_SEAT=moonlight \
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
    for_window [title="^World of Warcraft$"] fullscreen enable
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

# Sunshine: desk streams its own screen, niri's, to Moonlight on another
# device, for using desk from elsewhere (2026-11-26). Its one entry is
# Desktop: WoW from Moonlight is played on the second seat
# (moonlight-seat.nix), a screen of its own, not on this one (the owner,
# 2026-12-02). The client only shows the picture and sends back keyboard,
# mouse and controller.
#
# Tailnet-only, like everything desk serves: tailscale0 is trusted
# (modules/nixos/tailscale.nix), so openFirewall stays off and nothing on the
# Wi-Fi reaches the ports (47984-48010). Away from home, Moonlight connects
# to `desk` through Tailscale; T-Mobile's carrier-grade NAT leaves no port to
# forward anyway.
#
# Capture is niri's wlr-screencopy, as the session user: no cap_sys_admin
# wrapper, which KMS capture would need. niri renders on the iGPU and the
# monitor hangs off the iGPU's HDMI-A-2 (docs/desktop-migration.md), so the
# frame is already on the iGPU, and the iGPU's VCN encodes it there: no copy
# across PCIe, and the dGPU's time stays the game's. By path, not
# renderD129: the render nodes' numbers follow probe order (the dGPU is
# renderD128 today). Tried by hand on 2026-11-26, Sunshine as n8 in the
# running session: it found HDMI-A-2 at 3440x1440 and h264_vaapi and
# hevc_vaapi on the iGPU; av1_vaapi has no entrypoint there, so no AV1.
#
# What Moonlight gets is the monitor's own mode, 3440x1440: there is no
# virtual display, so a 16:10 client shows it letterboxed. Ask Moonlight for
# 3440x1440 (or 2560x1080 to save bandwidth) rather than the client's size.
#
# niri draws nothing while its monitors are off, so swayidle's
# power-off-monitors (home/desktop.nix; disabled there since 2026-12-24, for
# a niri memory leak) would leave a black stream: each app
# below powers them back on as a stream starts. Moonlight's input arrives
# through uinput, which niri should count as activity (not yet seen in a
# stream). A monitor unplugged, or switched off
# hard enough to drop hot-plug, leaves niri no output to capture at all.
#
# Set by hand once (README, "desk (once, after its first switch)"): the web
# UI's login and pairing each client, both kept in ~/.config/sunshine.

{ lib, pkgs, ... }:

let
  niri = lib.getExe pkgs.niri;
  # The module clears PATH for the tray's sake, so commands are absolute.
  wakeMonitors = {
    do = "${niri} msg action power-on-monitors";
    undo = "";
  };
in
{
  services.sunshine = {
    enable = true;
    autoStart = true;
    capSysAdmin = false;
    openFirewall = false;
    settings = {
      sunshine_name = "desk";
      capture = "wlr";
      encoder = "vaapi";
      adapter_name = "/dev/dri/by-path/pci-0000:12:00.0-render";
    };
    applications.apps = [
      {
        name = "Desktop";
        prep-cmd = [ wakeMonitors ];
      }
    ];
  };

  # Both Sunshines (this one and moonlight-seat.nix's) make their keyboards
  # and mice through /dev/uinput. Without this, access came only from
  # logind's uaccess ACL, given to the session active on seat0. On
  # 2026-12-22 niri was restarted over ssh while tty2 was on screen, and
  # tty1's session became active 17 s after both Sunshines had started: they
  # ran with no input devices and Moonlight showed no cursor. The group
  # (the rule that gives it /dev/uinput, mode 0660, comes with
  # hardware.uinput) does not depend on the session. Takes a reboot: the
  # lingering user manager keeps the groups it started with.
  hardware.uinput.enable = true;
  users.users.n8.extraGroups = [ "uinput" ];
}

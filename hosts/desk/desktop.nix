# The desktop session — system half. The user half is home/desktop.nix.
#
# niri, assembled a la carte: no prebuilt shell, no display manager, no screen
# locker. Decided 2026-09-23; the reasoning is in docs/desktop-migration.md,
# "The desktop session".
#
# Host-scoped rather than in modules/nixos/, per the README's rule: a module
# lives in modules/ only if it evaluates correctly on every host, and
# modules/nixos/ is imported unconditionally by the WSL box, which wants none
# of this. Promote it the day a second machine does.

{ lib, pkgs, ... }:

{
  # niri 26.12 ahead of nixpkgs, for the GPU memory leak: the renderer's
  # texture cache was never cleaned up (niri issue #3295), fixed in v26.12
  # ("Clean up renderer cache periodically"). nixpkgs still has 26.04. An
  # overlay, not just programs.niri.package, so the scripts that call
  # `niri msg` through pkgs.niri (multibox-layout, focus-or-launch, the power
  # menu, streaming, gaming, swayidle) talk to the same niri that runs. The
  # override goes once nixpkgs has 26.12; the assertion below says when.
  nixpkgs.overlays = [
    (_final: prev: {
      niri = prev.niri.overrideAttrs (finalAttrs: old: {
        version = "26.12";
        src = prev.fetchFromGitHub {
          owner = "niri-wm";
          repo = "niri";
          tag = "v${finalAttrs.version}";
          hash = "sha256-wEZbbqNJKD1faBXwjys5UPa6My0rahSmk6VC/nAy2A0=";
        };
        cargoDeps = prev.rustPlatform.fetchCargoVendor {
          inherit (finalAttrs) pname version src;
          hash = "sha256-GlP/o9r1b2xsgH7Op26+zRV5KLZIFfyKJ64Tbe/GRT0=";
        };
        passthru = old.passthru // { nixpkgsVersion = old.version; };
      });
    })
  ];

  assertions = [
    {
      assertion = !(lib.versionAtLeast pkgs.niri.nixpkgsVersion "26.12");
      message = "nixpkgs has niri ${pkgs.niri.nixpkgsVersion}: remove the niri 26.12 overlay in hosts/desk/desktop.nix.";
    }
  ];

  # The compositor. nixpkgs' module is enough — no new flake input — and it
  # wires the xdg portals (gnome + gtk) that screen sharing and file pickers
  # need.
  programs.niri.enable = true;

  # An OOM kill of anything in niri.service's cgroup — and Chrome, spawned
  # from niri's binds, lives there — kills the session too under the default
  # OOMPolicy=stop: systemd stops the whole unit. On 2026-10-17 a global OOM
  # took one Chrome renderer and, with it, niri and every window. continue
  # leaves the kernel's choice of victim at that one process.
  systemd.user.services.niri.serviceConfig.OOMPolicy = "continue";

  # Autologin on tty1, and no screen lock anywhere. The security story is not
  # "the session is locked"; it is that anything sensitive sits behind its own
  # encryption — gnome-keyring below, holding Chrome's secrets under a
  # password of its own.
  #
  # Every login, not just the first of each boot (no autologinOnce): when niri
  # quits or crashes, tty1 logs back in and starts it again, with no trip to
  # the keyboard. The cost: logging out logs straight back in, a niri that
  # cannot start loops on tty1 (ssh in to fix it), and the other ttys log in
  # without a prompt too.
  services.getty.autologinUser = "n8";

  # Secret Service, which is what Chrome and most apps expect. Autologin has no
  # password to unlock it with, so it starts locked and asks for its own
  # password on first use each boot. That is the intended behaviour, not a
  # misconfiguration.
  services.gnome.gnome-keyring.enable = true;

  # Audio. PipeWire replaces PulseAudio wholesale; the compat shim keeps
  # PulseAudio clients working.
  services.pulseaudio.enable = false;
  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    alsa.support32Bit = true;
    pulse.enable = true;
  };

  # Fonts. Without this a fresh install renders boxes in the panel and the
  # terminal, which reads as a broken session rather than a missing package.
  fonts = {
    enableDefaultPackages = true;
    packages = with pkgs; [
      noto-fonts
      noto-fonts-color-emoji
      nerd-fonts.jetbrains-mono
    ];
  };

  # The default terminal, by the freedesktop Default Terminal spec: anything
  # that asks for "a terminal" (niri's Mod+Return, the launcher, GLib apps) runs
  # xdg-terminal-exec, which opens this desktop entry. Ghostty itself is
  # installed by home-manager (home/desktop.nix).
  xdg.terminal-exec = {
    enable = true;
    settings.default = [ "com.mitchellh.ghostty.desktop" ];
  };

  environment.systemPackages = with pkgs; [
    # niri has no built-in Xwayland; it starts this on demand. Steam needs it.
    xwayland-satellite
    wl-clipboard
    pwvucontrol

    # notify-send. Quickshell is the daemon, but nothing shipped the client, so
    # the plan's own `notify-send test` was an unrunnable check until
    # 2026-09-24 — and any script wanting to reach the desktop had no way to.
    libnotify

    # Chrome must be told where the keyring is. It picks its password store by
    # guessing the desktop from XDG_CURRENT_DESKTOP, does not recognise
    # "niri", and falls back to `basic` — which keeps saved passwords and
    # cookie keys on disk under a hard-coded key. That would quietly defeat
    # the secondary encryption this no-lock setup depends on.
    #
    # Vulkan, not GL: on GL, Chrome has twice faulted the iGPU (a gfxhub page
    # fault from chrome:cs0), the ring hung and amdgpu reset the GPU, and niri
    # aborts on a reset — the whole session gone (2026-09-28, 2026-10-15).
    # ANGLE on Vulkan takes Chrome off that driver path. The RX 6600 XT is on
    # amdgpu too and Vulkan would happily pick it, so MESA_VK_DEVICE_SELECT
    # (the `!` hides every other device) keeps Chrome on the iGPU niri renders
    # with — and, set on Chrome's wrapper only, leaves games their dGPU.
    # Check it took: chrome://gpu, GL_RENDERER names Vulkan and the Raphael iGPU.
    ((google-chrome.override {
      commandLineArgs = lib.concatStringsSep " " [
        "--password-store=gnome-libsecret"
        "--use-angle=vulkan"
        "--enable-features=VulkanFromANGLE,DefaultANGLEVulkan"
      ];
    }).overrideAttrs (old: {
      postFixup = (old.postFixup or "") + ''
        wrapProgram $out/bin/google-chrome-stable \
          --set MESA_VK_DEVICE_SELECT '1002:164e!'
      '';
    }))
  ];

  # operator=n8 lets the panel's Tailscale tile (home/quickshell/Tailscale.qml)
  # run `tailscale up`/`down` and set the exit node without sudo; without it
  # the tile could only show status. Desk-only: modules/nixos/tailscale.nix is
  # shared with wsl, which has no desktop.
  services.tailscale.extraSetFlags = [ "--operator=n8" ];

  # google-chrome is unfree, and it is allowed by name in flake.nix's
  # unfreePredicate — not here. The flake's `home` helper sets that predicate,
  # and a second allowUnfreePredicate in this file would silently replace it
  # (or be replaced by it) rather than add to it.
}

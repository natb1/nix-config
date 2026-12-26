# Memory headroom: compressed swap in RAM (zram), and earlyoom, which acts
# before the machine locks up.
#
# desk has 32 GB and had no swap at all, so anything over the limit went
# straight to the kernel's out-of-memory killer. On 2026-12-22 that killed
# both game clients and a browser tab while several analysis runs overlapped.
#
# zram is a swap device that lives in RAM and compresses what is put on it.
# Idle pages (a game client in the background, a Python heap waiting on a
# child) compress about 3 to 1, so the machine degrades by slowing down a
# little instead of by killing something. Nothing touches the NVMe.
#
# memoryPercent is the device's *uncompressed* size: 50% is about 16 GB of
# swap, which costs about 5 GB of RAM when completely full at 3:1 and nothing
# while empty.
#
# The sysctls are the usual ones for swap that is faster than the page cache's
# backing disk: prefer swapping anonymous pages over dropping file cache
# (swappiness above 100), and read back one page at a time (page-cluster 0),
# since readahead buys nothing on a RAM device.
#
# Which process dies if memory does run out is set per service: the WoW desk
# refresh and the sales collector mark themselves as preferred victims
# (OOMScoreAdjust in home/wow-desk-refresh.nix and home/wow-sales-rp.nix).
#
# The kernel only kills when an allocation fails outright. With zram it keeps
# compressing instead, and on 2026-12-26 the machine hung that way and had to
# be reset; the log shows no kill at all. earlyoom watches the memory still
# available and stops one process while the machine still responds: SIGTERM
# under 5% (about 1.4 GB), SIGKILL under 2.5%. It acts only when memory and
# swap are both under their thresholds, so the swap thresholds of 100% make it
# look at memory alone: free zram is not room, its pages live in the same RAM.
#
# It takes the process with the highest oom score, so the services above and
# the analysis runs (score 1000) go first. The game clients and the Claude
# sessions are marked to avoid: they go only if nothing else is left. The names
# are the kernel's, cut at 15 characters (".claude-unwrapp").

{ ... }:

{
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
  };

  services.earlyoom = {
    enable = true;
    freeMemThreshold = 5;
    freeSwapThreshold = 100;
    freeSwapKillThreshold = 100;
    extraArgs = [
      "--avoid"
      "^(Wow.exe|.claude-unwrapp|claude|sshd|systemd|sway|niri|Xwayland)$"
    ];
  };

  boot.kernel.sysctl = {
    "vm.swappiness" = 180;
    "vm.page-cluster" = 0;
  };
}

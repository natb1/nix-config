# Memory headroom: compressed swap in RAM (zram).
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

{ ... }:

{
  zramSwap = {
    enable = true;
    algorithm = "zstd";
    memoryPercent = 50;
  };

  boot.kernel.sysctl = {
    "vm.swappiness" = 180;
    "vm.page-cluster" = 0;
  };
}

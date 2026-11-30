# Playwright for desk: the CLI, its Node modules and nixpkgs' matching
# browsers. Playwright's own `playwright install` downloads browsers that do
# not run on NixOS, so they come from pkgs.playwright-driver.browsers, the
# build that matches pkgs.playwright-test.
#
#   node -e "require('playwright').chromium.launch()..."   (NODE_PATH below)
#   playwright test                                       (the CLI)
#
# The variables are set for login shells and for systemd user services
# (Claude Code's remote-control daemon among them), so its sessions find
# Playwright too. A project that pins its own @playwright/test version needs
# that same version's browsers, not these.

{ pkgs, ... }:

let
  vars = {
    NODE_PATH = "${pkgs.playwright-test}/lib/node_modules";
    PLAYWRIGHT_BROWSERS_PATH = "${pkgs.playwright-driver.browsers}";
    PLAYWRIGHT_SKIP_VALIDATE_HOST_REQUIREMENTS = "true";
  };
in
{
  home.packages = [ pkgs.playwright-test ];
  home.sessionVariables = vars;
  systemd.user.sessionVariables = vars;
}

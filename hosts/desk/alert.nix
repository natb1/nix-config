# The alert for a failed system unit (media.nix's restic and scrub,
# principal-state.nix's privacy check): the script of an OnFailure unit. An email
# with the failed run's log (mail.nix), then a desktop pop-up. These are
# system units, so the pop-up has to reach into n8's session bus, and fails
# if nobody is logged in; the mail fails when the network is down, the
# likeliest reason a backup failed. So neither waits on the other: both
# are tried, and the alert unit fails if either did.

{ pkgs }:

{ unit, subject, app, title }: ''
  mail=0
  {
    echo 'To: nathan@natb1.com'
    echo "Subject: ${subject}"
    echo
    # -I: the latest invocation, i.e. the run that failed.
    ${pkgs.systemd}/bin/journalctl -u "${unit}" -I -n 100 --no-pager
  } | ${pkgs.msmtp}/bin/msmtp -t || mail=$?

  uid=$(${pkgs.coreutils}/bin/id -u n8)
  ${pkgs.util-linux}/bin/runuser -u n8 -- \
    ${pkgs.coreutils}/bin/env DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$uid/bus" \
    ${pkgs.libnotify}/bin/notify-send -u critical -a ${app} \
      "${title}" "journalctl -u ${unit}"
  exit "$mail"
''

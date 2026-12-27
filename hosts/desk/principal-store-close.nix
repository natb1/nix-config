# The offsite copy of the sessions' store at a sitting's close: a restic job
# with no timer, which the sessions' own user may start, and nothing else.
# One start makes a fresh checked copy of the store
# (principal-store-backup.nix) and sends the folder of copies offsite. The
# nightly job (media.nix) still carries the same folder with everything else,
# on its own.
#
# A repository of its own, beside the nightly job's: the nightly check holds
# that one's lock for hours, and a close must not wait for it. Everything
# about reaching the host is the nightly job's, by reference, but the ssh
# key: the host serves each key one directory, whatever the client asks for,
# so a second directory takes a second key. This job makes that key on its
# first run, beside the nightly job's (the same name with -close), and makes
# the repository once the host accepts the key. The repository password is
# the nightly job's, so there is no second one to lose. By hand, once: the
# key's line on the host (README, unmanaged state). Until then each run fails
# and alerts, which is the truth: nothing went offsite.
#
# Failures: tried again every 10 minutes, for at most 4 starts in 2 hours,
# the caller's own included; then the unit stays failed and alerts, once.
# Not tried again: exit 3 (restic: the snapshot is saved, a file was
# unreadable) and the two refusals below. The limit holds however slow the
# attempts are: 4 x (15 min timeout + 10 min) is under 2 hours. A reboot
# loses the retry; the nightly job is what is left then.
#
# The user's side fills the folder and starts the job, and the host lets
# nobody here delete, so a runaway session could fill it. Hence the start
# limit, and the gate: a folder with anything in it but the dated copies and
# their temporaries (exit 20), or over maxBytes (exit 21), is refused. At
# most 4 x maxBytes in 2 hours. The gate looks before restic reads: it stops
# a fault, not a swap made between the two.
#
# What the caller reads, in /var/lib/principal-close (root's, 0755):
# last.json, written after every attempt, and last-ok.json, the same but only
# after a success:
#   { started, finished, result: ok|failed|skipped, exit, copy: {name, mtime} }
# Times are strings of whole nanoseconds since the epoch, never rounded: a
# rounded one could pass a copy made just before a commit as made after it.
# `copy` is the newest copy, looked up before restic reads, so the file never
# claims more than went. The close is offsite when result is ok and
# copy.mtime is not before the caller's last commit; `ok` alone is not
# enough, since the store copy can fail, or be skipped, and the older copies
# still go. `skipped`: there is no folder of copies yet, so no store.
#
# No prune (the host refuses it) and no check: a check needs the lock alone,
# which a dropped run's leftover lock would deny it.

{ config, lib, pkgs, ... }:

let
  name = "principal-close";
  unit = "restic-backups-${name}";

  nightly = config.services.restic.backups.media;
  inherit (config.principalStore) user;
  copies = "${config.principalStore.home}/store/backup";
  maxBytes = 1024 * 1024 * 1024;

  # The nightly job's ssh command, with the other key. Replaced, not added:
  # ssh offers its keys in turn, and the nightly key would be accepted first
  # and lead to the nightly repository.
  splitKey = builtins.match "(.* -i )([^ ]+)( .*)";
  keys = map (m: builtins.elemAt m 1) (lib.filter (m: m != null) (map splitKey nightly.extraOptions));
  key = "${lib.head keys}-close";
  withKey = o:
    let m = splitKey o; in
    if m == null then o else "${builtins.elemAt m 0}${key}${builtins.elemAt m 2}";

  alert = import ./alert.nix { inherit pkgs; };

  # Subcommands, in the order the unit runs them. $RUNTIME_DIRECTORY and
  # $STATE_DIRECTORY are systemd's.
  tool = pkgs.writeShellApplication {
    name = "principal-store-close";
    runtimeInputs = [ pkgs.coreutils pkgs.findutils pkgs.jq pkgs.openssh ];
    text = ''
      dir=${lib.escapeShellArg copies}
      key=${lib.escapeShellArg key}
      dated='.*/principal-[0-9]{4}-[0-9]{2}-[0-9]{2}\.db'
      now() { date +%s%N; }

      case ''${1:-} in
        # ExecCondition: exit 1 skips the run without failing the unit.
        condition)
          now >"$RUNTIME_DIRECTORY/started"
          if [ ! -e "$dir" ] && [ ! -L "$dir" ]; then
            echo "no folder of copies, so no store yet; nothing sent"
            exit 1
          fi
          ;;

        key)
          if [ ! -e "$key" ]; then
            ssh-keygen -q -t ed25519 -N "" -C store-close -f "$key"
            echo "made this job's ssh key; the offsite host has yet to be told of it (README)"
          fi
          ;;

        gate)
          if [ -L "$dir" ] || [ ! -d "$dir" ]; then
            echo "the folder of copies is not a plain folder; refused" >&2
            exit 20
          fi
          # Counted, never printed: the names are the user's side's.
          other=$(find "$dir" -mindepth 1 -maxdepth 1 -regextype posix-extended \
            ! \( -type f -regex "$dated"'(\.tmp(-wal|-shm|-journal)?)?' \) -printf x | wc -c)
          if [ "$other" -ne 0 ]; then
            echo "$other entries in the folder of copies are not dated copies; refused" >&2
            exit 20
          fi
          size=0
          while read -r s; do size=$(( size + s )); done < <(
            find "$dir" -mindepth 1 -maxdepth 1 -regextype posix-extended -type f -regex "$dated" -printf '%s\n')
          if [ "$size" -gt ${toString maxBytes} ]; then
            echo "the copies are $size bytes, over the cap of ${toString maxBytes}; refused" >&2
            exit 21
          fi
          # Seconds, a point and ten digits, then the name.
          newest=$(find "$dir" -mindepth 1 -maxdepth 1 -regextype posix-extended -type f -regex "$dated" \
            -printf '%T@ %f\n' | LC_ALL=C sort -n | tail -n 1)
          if [[ ! $newest =~ ^([0-9]+)\.([0-9]{9})[0-9]*\ (.+)$ ]]; then
            echo "no copy in the folder yet" >&2
            exit 1
          fi
          jq -n --arg name "''${BASH_REMATCH[3]}" --arg mtime "''${BASH_REMATCH[1]}''${BASH_REMATCH[2]}" \
            '{name: $name, mtime: $mtime}' >"$RUNTIME_DIRECTORY/copy.json"
          ;;

        # ExecStopPost: after failures and timeouts too.
        status)
          case ''${SERVICE_RESULT:-} in
            success) result=ok ;;
            exec-condition) result=skipped ;;
            *) result=failed ;;
          esac
          copy=null
          if [ -s "$RUNTIME_DIRECTORY/copy.json" ]; then copy=$(cat "$RUNTIME_DIRECTORY/copy.json"); fi
          put() {
            tmp=$(mktemp "$STATE_DIRECTORY/.status.XXXXXX")
            jq -n --arg started "$(cat "$RUNTIME_DIRECTORY/started")" --arg finished "$finished" \
              --arg result "$result" --arg exit "''${EXIT_STATUS:-}" --argjson copy "$copy" \
              '{started: $started, finished: $finished, result: $result, exit: $exit, copy: $copy}' >"$tmp"
            chmod 0644 "$tmp"
            mv -f "$tmp" "$STATE_DIRECTORY/$1"
          }
          finished=$(now)
          if [ "$result" = ok ]; then put last-ok.json; fi
          put last.json
          ;;

        *)
          echo "usage: principal-store-close condition|key|gate|status" >&2
          exit 2
          ;;
      esac
    '';
  };
in
{
  assertions = [{
    assertion = lib.length keys == 1;
    message = "principal-store-close.nix: the nightly job's options must name exactly one ssh key (-i)";
  }];

  services.restic.backups.${name} = {
    inherit (nightly) repository passwordFile;
    extraOptions = map withKey nightly.extraOptions;
    initialize = true;
    paths = [ copies ];
    exclude = [ "*.tmp" "*.tmp-*" ];
    extraBackupArgs = [ "--tag" "store-close" "--one-file-system" ];
    backupPrepareCommand = "${tool}/bin/principal-store-close key";
    backupCleanupCommand = "${tool}/bin/principal-store-close status";
    timerConfig = null;
  };

  systemd.services.${unit} = {
    # The store's copy first, as for the nightly job: wants, so a failed copy
    # alerts on its own and the older ones still go.
    wants = [ "principal-store-backup.service" ];
    after = [ "principal-store-backup.service" ];
    startLimitIntervalSec = 2 * 60 * 60;
    startLimitBurst = 4;
    unitConfig.OnFailure = "${unit}-failed.service";
    serviceConfig = {
      StateDirectory = name;
      StateDirectoryMode = "0755";
      TimeoutStartSec = "15min";
      Restart = "on-failure";
      RestartSec = "10min";
      # Straight to the next attempt, so OnFailure waits for the last one.
      RestartMode = "direct";
      RestartPreventExitStatus = [ 3 20 21 ];
      ExecCondition = "${tool}/bin/principal-store-close condition";
      # Before restic's own line. Not in the prepare command: systemd heeds
      # RestartPreventExitStatus only for ExecStart.
      ExecStart = lib.mkBefore [ "${tool}/bin/principal-store-close gate" ];
    };
  };

  # The alert, as for the nightly job. At most one an hour: past the start
  # limit, each further start would send another.
  systemd.services."${unit}-failed" = {
    description = "Alert: ${unit} failed";
    startLimitIntervalSec = 60 * 60;
    startLimitBurst = 1;
    serviceConfig.Type = "oneshot";
    script = alert {
      inherit unit;
      subject = "the sessions' store did not go offsite at a close";
      app = "restic";
      title = "The sessions' store did not go offsite";
    };
  };

  # This user, this unit, this verb. No subject.active, which the power
  # menu's rule asks for: the sessions run under the user's service manager,
  # outside any login session.
  security.polkit.enable = true;
  security.polkit.extraConfig = ''
    polkit.addRule(function (action, subject) {
      if (action.id == "org.freedesktop.systemd1.manage-units" &&
          action.lookup("unit") == "${unit}.service" &&
          action.lookup("verb") == "start" &&
          subject.user == "${user}") {
        return polkit.Result.YES;
      }
    });
  '';
}

# The store's offsite copy at a close (hosts/desk/principal-store-close.nix),
# the real module in a VM. The "offsite host" is the VM's own sshd, serving
# each key one append-only directory by a forced command, as the real one
# does; the nightly job is a stand-in with the same shape of options. Every
# name, key and password here is made up.
{ testers }:

testers.runNixOSTest {
  name = "principal-store-close";

  nodes.machine = { lib, pkgs, ... }:
    {
      imports = [
        ../hosts/desk/principal-store-backup.nix
        ../hosts/desk/principal-store-close.nix
      ];
      principalStore.user = "alice";
      # The store's copy fails, by design, with under 5 GB free.
      virtualisation.diskSize = 10240;

      users.users.alice = { isNormalUser = true; };
      users.users.bob = { isNormalUser = true; };
      users.users.vault = { isNormalUser = true; };
      services.openssh.enable = true;
      environment.systemPackages = [ pkgs.sqlite pkgs.rclone pkgs.jq ];

      services.restic.backups.media = {
        initialize = true;
        paths = [ "/srv/big" "/home/alice/.claude/principal" ];
        repository = "rclone:";
        passwordFile = "/etc/fake/password";
        extraOptions = [
          "rclone.program='ssh -p 22 -i /etc/fake/key -o BatchMode=yes -o StrictHostKeyChecking=accept-new vault@localhost'"
        ];
        timerConfig = null;
      };

      systemd.services.restic-backups-principal-close.serviceConfig.RestartSec = lib.mkForce "15s";
      # Counted, not mailed.
      systemd.services.principal-store-backup-failed.script = lib.mkForce "true";
      systemd.services.restic-backups-principal-close-failed.script = lib.mkForce "echo alert >>/var/alerts";
    };

  testScript = ''
    import json

    UNIT = "restic-backups-principal-close.service"
    DIR = "/home/alice/.claude/principal/store/backup"
    DB = "/home/alice/.claude/principal/store/principal.db"

    def as_user(user, cmd):
        # No login session, no polkit agent: as a session's own commands run.
        return f"setpriv --reuid {user} --regid users --init-groups -- {cmd}"

    def start(extra=""):
        machine.succeed(as_user("alice", f"systemctl --no-ask-password start --no-block {extra} {UNIT}"))

    def now():
        return int(machine.succeed("date +%s%N"))

    def commit():
        machine.succeed(as_user("alice", f"sqlite3 {DB} 'insert into t default values'"))
        return now()

    def status(which="last"):
        s = json.loads(machine.succeed(as_user("alice", f"cat /var/lib/principal-close/{which}.json")))
        assert set(s) == {"started", "finished", "result", "exit", "copy"}, s
        return s

    def wait_new(t0):
        machine.wait_until_succeeds(
            f"[ $(jq -r .finished /var/lib/principal-close/last.json) -ge {t0} ]", timeout=120)
        return status()

    def saved(s, t0):
        return s["result"] == "ok" and int(s["copy"]["mtime"]) >= t0

    def alerts():
        return int(machine.succeed("touch /var/alerts; wc -l </var/alerts"))

    def quiet():
        machine.wait_until_succeeds(
            f"systemctl show -p ActiveState --value {UNIT} | grep -qxE 'inactive|failed'", timeout=120)

    def fresh():
        # As root: clear the start limits between the cases.
        machine.succeed(f"systemctl stop {UNIT}")
        machine.succeed("systemctl reset-failed")
        machine.succeed(f"systemctl reset-failed {UNIT} restic-backups-principal-close-failed.service || true")
        machine.succeed("rm -f /var/alerts")

    def authorise(key, directory):
        machine.succeed(
            "install -d -o vault -g users -m 0700 /home/vault/.ssh",
            f"printf 'command=\"/run/current-system/sw/bin/rclone serve restic --stdio --append-only {directory}\",restrict %s\\n' "
            f"\"$(cat {key}.pub)\" >>/home/vault/.ssh/authorized_keys",
            "chown vault /home/vault/.ssh/authorized_keys; chmod 0600 /home/vault/.ssh/authorized_keys")

    def snapshots(job):
        return json.loads(machine.succeed(f"restic-{job} snapshots --json"))

    machine.wait_for_unit("multi-user.target")
    machine.wait_for_unit("sshd.service")
    machine.succeed(
        "install -d -m 0700 /etc/fake; mkdir -p /srv/big; echo big >/srv/big/file",
        "echo made-up >/etc/fake/password; chmod 0600 /etc/fake/password",
        "ssh-keygen -q -t ed25519 -N ''' -f /etc/fake/key")
    authorise("/etc/fake/key", "nightly")

    with subtest("no store yet: skipped, not failed"):
        t0 = now()
        start()
        s = wait_new(t0)
        assert s["result"] == "skipped", s
        quiet()
        machine.fail(f"systemctl is-failed {UNIT}")
        assert alerts() == 0

    machine.succeed(
        as_user("alice", "mkdir -p /home/alice/.claude/principal/store"),
        as_user("alice", "sh -c 'echo {\\\"store_id\\\": 1} >/home/alice/.claude/principal/state.json'"),
        as_user("alice", f"sqlite3 {DB} 'pragma journal_mode=wal; create table t (id integer primary key)'"))
    machine.succeed("systemctl start restic-backups-media.service")
    fresh()

    with subtest("the host does not know the key, then does: it goes with no second start"):
        t0 = commit()
        start()
        s = wait_new(t0)
        assert s["result"] == "failed", s
        assert alerts() == 0, "alerted while still trying"
        machine.succeed("test $(stat -c %a:%U /etc/fake/key-close) = 600:root")
        authorise("/etc/fake/key-close", "close")
        machine.wait_until_succeeds("test -e /var/lib/principal-close/last-ok.json", timeout=90)
        quiet()
        s = status()
        assert saved(s, t0), s
        assert s == status("last-ok")
        assert alerts() == 0

    with subtest("only the folder of copies went, to a repository of its own"):
        snaps = snapshots("principal-close")
        assert len(snaps) == 1 and snaps[0]["paths"] == [DIR] and snaps[0]["tags"] == ["store-close"], snaps
        assert len(snapshots("media")) == 1
        machine.succeed("restic-principal-close restore latest --target /var/restored")
        n = machine.succeed(f"sqlite3 /var/restored{DIR}/{s['copy']['name']} 'select count(*) from t'")
        assert n.strip() == "1", n

    with subtest("the copy's time is the file's own, to the nanosecond"):
        want = machine.succeed(f"stat -c %.9Y {DIR}/{s['copy']['name']}").strip().replace(".", "")
        assert s["copy"]["mtime"] == want, (s, want)

    with subtest("ok is not saved: the store copy skipped by the job mode"):
        fresh()
        t0 = commit()
        start("--job-mode=ignore-dependencies")
        s = wait_new(t0)
        assert s["result"] == "ok" and not saved(s, t0), s

    with subtest("ok is not saved: the store copy failed"):
        fresh()
        machine.succeed(f"mv {DB} {DB}.away")
        t0 = now()
        start()
        s = wait_new(t0)
        assert s["result"] == "ok" and not saved(s, t0), s
        machine.succeed(f"mv {DB}.away {DB}")

    with subtest("two starts at once are one or two runs, and the last is fresh"):
        fresh()
        start()
        t0 = commit()
        start()
        s = wait_new(t0)
        quiet()
        if not saved(status(), t0):
            start()
            machine.wait_until_succeeds(
                f"[ $(jq -r .copy.mtime /var/lib/principal-close/last.json) -ge {t0} ]", timeout=90)
        assert saved(status(), t0)

    with subtest("a strange name is refused at once, and stays out of the status"):
        fresh()
        before = len(snapshots("principal-close"))
        machine.succeed(f"touch {DIR}/$'principal-\"x\",\\n\"y\": 1.db'")
        t0 = now()
        start()
        s = wait_new(t0)
        quiet()
        assert s["result"] == "failed" and s["exit"] == "20" and s["copy"] is None, s
        machine.wait_until_succeeds("test -s /var/alerts", timeout=30)
        assert alerts() == 1
        machine.succeed(f"find {DIR} -name '*x*' -delete")

    with subtest("over the cap: refused"):
        fresh()
        machine.succeed(f"truncate -s 1100M {DIR}/principal-2020-01-01.db")
        t0 = now()
        start()
        s = wait_new(t0)
        quiet()
        assert s["result"] == "failed" and s["exit"] == "21", s
        machine.succeed(f"rm {DIR}/principal-2020-01-01.db")
        assert len(snapshots("principal-close")) == before

    with subtest("the user may start this unit and do nothing else"):
        # Still failed from the last case, so loaded: `kill` on a unit that is
        # not loaded fails before the right is asked.
        machine.succeed(f"systemctl is-failed {UNIT}")
        for cmd in [
            f"stop {UNIT}", f"restart {UNIT}", f"try-restart {UNIT}", f"reload-or-restart {UNIT}",
            f"kill {UNIT}", f"reset-failed {UNIT}", f"set-property --runtime {UNIT} CPUWeight=1",
            f"clean {UNIT}", "daemon-reload",
            "start restic-backups-media.service", "start principal-store-backup.service",
            "start restic-backups-principal-close-failed.service",
        ]:
            out = machine.fail(as_user("alice", f"systemctl --no-ask-password {cmd} 2>&1"))
            # Refused for want of the right, not for some other reason.
            assert "authentication" in out.lower() or "access denied" in out.lower(), (cmd, out)
        # Refused for anyone: the unit does not allow it.
        machine.fail(as_user("alice", f"systemctl --no-ask-password isolate {UNIT}"))
        machine.fail(as_user("alice", f"systemd-run --no-ask-password --unit={UNIT} touch /var/owned"))
        machine.fail("test -e /var/owned")
        machine.fail(as_user("bob", f"systemctl --no-ask-password start {UNIT}"))
        machine.fail(as_user("alice", "touch /var/lib/principal-close/last.json"))
        machine.fail(as_user("alice", "cat /etc/fake/key-close"))

    with subtest("the host refuses to delete"):
        machine.fail("restic-principal-close forget latest")
        assert len(snapshots("principal-close")) == before

    with subtest("a host that stays away: four attempts, one alert, then no more"):
        fresh()
        machine.succeed("mv /home/vault/.ssh/authorized_keys /home/vault/.ssh/away")
        since = machine.succeed("date +%s").strip()
        start()
        machine.wait_until_succeeds("test -s /var/alerts", timeout=180)
        machine.succeed(f"systemctl is-failed {UNIT}")
        machine.sleep(20)
        n = machine.succeed(
            f"journalctl -u {UNIT} --since @{since} -o cat | grep -c '^Starting '").strip()
        assert n == "4", n
        assert alerts() == 1
        # Past the limit a start is accepted and nothing runs: no status.
        t0 = now()
        start()
        machine.sleep(5)
        assert int(status()["finished"]) < t0
        assert alerts() == 1
  '';
}

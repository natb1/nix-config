# The store's daily copy (hosts/desk/principal-store-backup-script.nix), run
# on a scratch home with a made-up store: tables `alpha` and `beta`, a few
# invented rows. A second build of the script, with a sqlite3 that spoils
# each copy it makes, stands for a copy that fails its check.
{ runCommand, callPackage, writeShellScriptBin, sqlite, coreutils }:

let
  backup = callPackage ../hosts/desk/principal-store-backup-script.nix { };
  # The real sqlite3, but after a `.backup` it writes over the copy's second
  # page (a table's root) with junk, as a bad disk might.
  spoiling = writeShellScriptBin "sqlite3" ''
    ${sqlite}/bin/sqlite3 "$@" || exit
    for a in "$@"; do
      case $a in
        ".backup '"*)
          f=''${a#".backup '"}; f=''${f%"'"}
          ${coreutils}/bin/head -c 4096 /dev/zero | ${coreutils}/bin/tr '\0' '\377' |
            ${coreutils}/bin/dd of="$f" bs=4096 seek=1 conv=notrunc status=none
          ;;
      esac
    done
  '';
  spoiled = callPackage ../hosts/desk/principal-store-backup-script.nix { sqlite = spoiling; };
in
runCommand "principal-store-backup-test" { nativeBuildInputs = [ sqlite ]; } ''
  fail() { echo "principal-store-backup: $*" >&2; exit 1; }
  run() { ${backup}/bin/principal-store-backup "$@"; }
  h=$TMPDIR/home db=$TMPDIR/home/store/principal.db b=$TMPDIR/home/store/backup
  today=$(date +%F)
  big=1000000000000000000

  # 1. No state.json: exit 0, "no store", nothing made.
  mkdir -p "$h"
  run "$h" >"$TMPDIR/out" 2>&1 || fail "no state.json, but it failed"
  grep -q "no store" "$TMPDIR/out" || fail "no state.json, and it did not say no store"
  [ -z "$(ls -A "$h")" ] || fail "no state.json, and something was made: $(ls -A "$h")"
  # state.json holding only the plugin registry's keys, no store_id: no
  # store yet, exit 0, nothing made.
  echo '{"projects":{"made-up":{}},"sittings":[]}' >"$h/state.json"
  run "$h" >"$TMPDIR/out" 2>&1 || { cat "$TMPDIR/out" >&2; fail "state.json with no store_id, but it failed"; }
  grep -q "no store" "$TMPDIR/out" || fail "state.json with no store_id, and it did not say no store"
  [ "$(ls -A "$h")" = state.json ] || fail "state.json with no store_id, and something was made: $(ls -A "$h")"
  # An unreadable state.json is a fault, not "no store" (skipped if the
  # build user can read it anyway).
  chmod 000 "$h/state.json"
  if [ ! -r "$h/state.json" ]; then
    run "$h" 2>/dev/null && fail "unreadable state.json, but it exited 0"
  fi
  chmod 600 "$h/state.json"
  # state.json naming a store but no store: a loss, reported.
  echo '{"store_id":"made-up","host":"desk"}' >"$h/state.json"
  run "$h" 2>/dev/null && fail "state.json with no store, but it exited 0"
  [ ! -e "$h/store" ] || fail "state.json with no store, and a store folder was made"

  # 2. A made-up store in WAL mode, with a writer holding it open: some rows
  # committed into the WAL and not checkpointed, more written in an open
  # transaction.
  mkdir -m 0700 "$h/store"
  sqlite3 "$db" "PRAGMA journal_mode=WAL;" >/dev/null
  sqlite3 "$db" "CREATE TABLE alpha(id INTEGER PRIMARY KEY, name TEXT);
    CREATE TABLE beta(id INTEGER PRIMARY KEY, alpha_id INTEGER, note TEXT);
    INSERT INTO alpha(name) VALUES ('one'), ('two'), ('three');
    INSERT INTO beta(alpha_id, note) VALUES (1, 'first'), (2, 'second');"
  mkfifo "$TMPDIR/w"
  sqlite3 "$db" <"$TMPDIR/w" >"$TMPDIR/writer" 2>&1 &
  writer=$!
  exec 3>"$TMPDIR/w"
  printf '%s\n' ".bail on" ".timeout 10000" "PRAGMA wal_autocheckpoint=0;" \
    "INSERT INTO alpha(name) VALUES ('four');" \
    "BEGIN IMMEDIATE;" "INSERT INTO alpha(name) VALUES ('uncommitted');" \
    ".print held" >&3
  # Wait for the writer's own word that 'four' is committed and its
  # transaction is open. A refused second writer does not say that: the
  # commit of 'four' refuses one too.
  for i in $(seq 100); do
    grep -qx held "$TMPDIR/writer" && break
    sleep 0.1
  done
  grep -qx held "$TMPDIR/writer" || { cat "$TMPDIR/writer" >&2; fail "the writer never held its transaction"; }
  sqlite3 "$db" "BEGIN IMMEDIATE; ROLLBACK;" 2>/dev/null && fail "the writer never held its transaction"
  [ -s "$db-wal" ] || fail "the made-up store has no WAL"

  run "$h" >"$TMPDIR/out" 2>&1 || { cat "$TMPDIR/out" >&2; fail "a good store, and it failed"; }
  [ -f "$b/principal-$today.db" ] || fail "no dated copy: $(ls "$b")"
  [ "$(sqlite3 "$b/principal-$today.db" "PRAGMA integrity_check;")" = ok ] || fail "the copy is not ok"
  for t in alpha beta; do
    [ "$(sqlite3 "$b/principal-$today.db" "SELECT * FROM $t ORDER BY id;")" = \
      "$(sqlite3 "$db" "SELECT * FROM $t ORDER BY id;")" ] || fail "rows of $t differ"
  done
  sqlite3 "$b/principal-$today.db" "SELECT name FROM alpha;" | grep -qx four || fail "a committed row in the WAL is not in the copy"
  sqlite3 "$b/principal-$today.db" "SELECT name FROM alpha;" | grep -q uncommitted && fail "an uncommitted row is in the copy"
  [ -z "$(ls "$b" | grep -v '^principal-....-..-..\.db$')" ] || fail "something beside the dated copy is left: $(ls "$b")"
  [ "$(stat -c %a "$b")" = 700 ] || fail "the backup folder is not 0700"

  # The writer commits and goes; a same-day rerun replaces that day's copy.
  printf '%s\n' "COMMIT;" ".quit" >&3
  exec 3>&-
  wait "$writer"
  run "$h" >/dev/null 2>&1 || fail "a same-day rerun failed"
  sqlite3 "$b/principal-$today.db" "SELECT name FROM alpha;" | grep -qx uncommitted || fail "a same-day rerun did not replace the copy"
  [ "$(ls "$b" | wc -l)" = 1 ] || fail "a same-day rerun left $(ls "$b" | wc -l) files"

  # 3. Eight older copies and today's: seven kept, the oldest gone.
  for d in 01 02 03 04 05 06 07 08; do cp "$b/principal-$today.db" "$b/principal-2001-01-$d.db"; done
  touch "$b/notes.txt"
  run "$h" >/dev/null 2>&1 || fail "a run with old copies failed"
  [ "$(ls "$b" | grep -c '^principal-.*\.db$')" = 7 ] || fail "not 7 copies kept: $(ls "$b")"
  [ ! -e "$b/principal-2001-01-01.db" ] && [ ! -e "$b/principal-2001-01-02.db" ] || fail "the oldest copies were kept"
  [ -e "$b/principal-2001-01-03.db" ] && [ -e "$b/principal-$today.db" ] || fail "a copy that should stay is gone"
  [ -e "$b/notes.txt" ] || fail "a file that is not a dated copy was removed"
  rm "$b"/principal-2001-*.db "$b/notes.txt"

  # 4. A copy that fails its check: the run fails, no dated copy is made and
  # none is left behind; an earlier day's copy is untouched.
  rm "$b/principal-$today.db"
  sqlite3 "$db" ".backup '$b/principal-2001-02-01.db'"
  before=$(sha256sum "$b/principal-2001-02-01.db")
  ${spoiled}/bin/principal-store-backup "$h" >"$TMPDIR/out" 2>&1 && fail "a spoiled copy, but it exited 0"
  grep -q "integrity_check did not say ok" "$TMPDIR/out" || { cat "$TMPDIR/out" >&2; fail "a spoiled copy, and not for the check"; }
  [ ! -e "$b/principal-$today.db" ] || fail "a spoiled copy took its dated name"
  [ "$(ls "$b")" = principal-2001-02-01.db ] || fail "a spoiled copy left files: $(ls "$b")"
  [ "$(sha256sum "$b/principal-2001-02-01.db")" = "$before" ] || fail "an earlier copy was changed"
  rm "$b/principal-2001-02-01.db"

  # 5. Free space. Under the floor before the copy (a floor larger than any
  # disk): refused, nothing copied.
  run "$h" 0 "$big" 2>"$TMPDIR/out" && fail "too little space, but the copy ran"
  grep -q "nothing copied" "$TMPDIR/out" || fail "too little space, and not refused for it"
  [ -z "$(ls "$b")" ] || fail "too little space, and something was copied: $(ls "$b")"
  # Under the warning level after the copy: fails, keeping the copy.
  run "$h" "$big" 0 2>"$TMPDIR/out" && fail "under the warning level, but it exited 0"
  grep -q "the copy is kept" "$TMPDIR/out" || fail "under the warning level, and not said"
  [ "$(sqlite3 "$b/principal-$today.db" "PRAGMA integrity_check;")" = ok ] || fail "under the warning level, and the copy was not kept"
  # Enough space both sides: 0.
  run "$h" 0 0 >/dev/null 2>&1 || fail "enough space, and it failed"

  touch "$out"
''

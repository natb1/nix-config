# The store's daily copy (principal-store-backup.nix): a dated copy of the
# sessions' SQLite store, made with SQLite's online backup API, checked, and
# kept beside the store for restic to send offsite.
#
# What guarantees the copy is whole:
#   - `.backup` reads through SQLite, as one more reader: a writer holding
#     the WAL open, or mid-transaction, is not torn into the copy; the copy is
#     the last committed state. Never a plain cp of the live file, which with
#     its -wal beside it can restore torn.
#   - The copy is written to a `.tmp` name (restic skips those, media.nix),
#     checked with PRAGMA integrity_check, which must print exactly `ok`,
#     fsynced, then renamed to its dated name and the folder fsynced. A
#     failed copy or check removes the temporary and fails; no dated name is
#     ever left half-written, and an earlier day's copy is never touched.
# What does not: the copy is only as good as the store at that moment; a
# store already wrong copies wrong, and checks ok. Seven days back is the
# limit.
#
# Free space (the store's own file system, the root disk): before the copy,
# refuse when less than twice the store's size plus the write floor is free;
# after it, fail (and so alert) when less than the warning level is free,
# keeping the copy.
{ writeShellApplication, coreutils, findutils, gnugrep, sqlite }:

writeShellApplication {
  name = "principal-store-backup";
  runtimeInputs = [ coreutils findutils gnugrep sqlite ];
  text = ''
    # HOME [WARN BYTES [FLOOR BYTES]]: the unit passes the home only; the
    # flake check aims it at a scratch home and moves the thresholds.
    # Defaults are the store's own (PRINCIPAL_WARN_FREE, PRINCIPAL_MIN_FREE).
    home=''${1:?usage: principal-store-backup HOME [WARN BYTES [FLOOR BYTES]]}
    warn=''${2:-5368709120}
    floor=''${3:-209715200}
    keep=7

    db=$home/store/principal.db
    dir=$home/store/backup

    # No store yet: the store is made once, by hand (`principal init`), and
    # this timer is in place before it. Nothing to copy, and no folder made.
    # state.json is shared with the plugin's registry, which keeps its own
    # keys there long before any store: only a "store_id" key says a store
    # was made. An unreadable state.json is a fault, never "no store".
    if [ ! -e "$home/state.json" ]; then
      echo "no store: $home/state.json is absent; nothing copied"
      exit 0
    fi
    rc=0
    grep -q '"store_id"' "$home/state.json" || rc=$?
    if [ "$rc" -eq 1 ]; then
      echo "no store: $home/state.json names no store_id; nothing copied"
      exit 0
    elif [ "$rc" -ne 0 ]; then
      echo "$home/state.json: unreadable; nothing copied" >&2
      exit 1
    fi
    # state.json names a store, so a missing file is a loss to report, as
    # principal-private reports a missing folder, never a quiet success.
    if [ ! -f "$db" ] || [ -L "$db" ]; then
      echo "$db: missing, or not a plain file, while $home/state.json names a store" >&2
      exit 1
    fi
    # The path goes into a quoted SQLite dot-command.
    case $dir in
      *"'"*) echo "$dir: a quote in the path; nothing copied" >&2; exit 1 ;;
    esac

    avail_of() { df -B1 --output=avail "$1" | tail -n 1 | tr -d ' '; }

    size=$(stat -c %s "$db")
    avail=$(avail_of "$home/store")
    need=$(( 2 * size + floor ))
    if [ "$avail" -lt "$need" ]; then
      echo "only $avail bytes free beside $db; the copy needs $need (twice the store and $floor); nothing copied" >&2
      exit 1
    fi

    if [ ! -d "$dir" ]; then
      mkdir -m 0700 "$dir"
    fi

    day=$(date +%F)
    final=$dir/principal-$day.db
    tmp=$final.tmp
    cleanup() { rm -f "$tmp" "$tmp-wal" "$tmp-shm" "$tmp-journal"; }
    # A leftover from a run that died: never resumed, made afresh.
    cleanup

    # -readonly: this run never writes the store, nor makes one.
    if ! sqlite3 -readonly -cmd ".timeout 10000" "$db" ".backup '$tmp'"; then
      echo "$db: the online backup failed; nothing kept" >&2
      cleanup
      exit 1
    fi
    check=$(sqlite3 "$tmp" "PRAGMA integrity_check;" 2>&1) || true
    if [ "$check" != ok ]; then
      echo "$tmp: integrity_check did not say ok; removed, nothing kept:" >&2
      printf '%s\n' "$check" | head -n 20 >&2
      cleanup
      exit 1
    fi
    # The check's connection closed cleanly, so no -wal or -shm is left; in
    # case, they go.
    rm -f "$tmp-wal" "$tmp-shm"
    sync "$tmp"
    # Over the same day's copy, if this ran before today: the later wins.
    mv -f "$tmp" "$final"
    sync "$dir"
    echo "copied $db to $final"

    # Seven kept: the dated names sort by date, so the first by name go.
    mapfile -t copies < <(find "$dir" -maxdepth 1 -type f \
      -regextype posix-extended -regex '.*/principal-[0-9]{4}-[0-9]{2}-[0-9]{2}\.db' | LC_ALL=C sort)
    n=''${#copies[@]}
    if [ "$n" -gt "$keep" ]; then
      for old in "''${copies[@]:0:$(( n - keep ))}"; do
        rm -f "$old"
        echo "removed $old"
      done
    fi

    avail=$(avail_of "$home/store")
    if [ "$avail" -lt "$warn" ]; then
      echo "only $avail bytes free beside $db, under the $warn warning level; the copy is kept" >&2
      exit 1
    fi
  '';
}

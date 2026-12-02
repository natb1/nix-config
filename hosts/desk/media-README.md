# desk media

Installed by hosts/desk/media.nix in github.com/natb1/nix-config, and
overwritten on every switch. Edit it there.

## Two shares

- `smb://desk/media` (`/Volumes/media` on the Mac) is the library. It is
  **read-only** over SMB.
- `smb://desk/media-staging` (`/Volumes/media-staging`) is where new files
  arrive. It is writable. On desk it is `/srv/media/staging`.

## Layout

```
movies/<Title> (<Year>) {tmdb-<id>}/<Title> (<Year>) {tmdb-<id>}[ - <edition>].<ext>
tv/<Show> (<Year>) {tmdb-<id>}/Season NN/<Show> (<Year>) - SxxEyy[ - <episode title>].<ext>
youtube/<channel>/<YYYY-MM-DD> - <title> [<video id>].<ext>
books/<author>/<series or title>/<title>[ (<variant>)].<ext>
books/<author>/<series>/<series> Vol. <N>[ - <title>].<ext>
rpg/<game>/<title>[ (<variant>)].<ext>
rpg/<game>/extras/<file>
music/<album artist>/<album> (<year>)/[<disc>-]<track> <title>.<ext>
```

The other folders on the share are not the library. `principal/`, on desk
only and hidden from the share, is private to desk's user n8: a copy of the
working state of Claude sessions, kept by an hourly timer so it rides the
offsite backup. Nothing is filed there. Since the share hides that name at
any depth, a library folder named `principal` (any case) would be hidden too.
A copy that would delete over a thousand entries in one run fails and alerts;
it catches up a thousand an hour by itself.

In `books/` and `rpg/` each folder is one series in Kavita. A book on its own
is in a folder of its title. A version is written `version 1.1`, not `v1.1`,
which Kavita would read as volume 1.1. An archive of images (`.zip` or `.cbz`)
is shown in Kavita as a second series of the game's name, beside its PDFs; a
zip's name spells its numbers out, since Kavita makes a series of a number in
it. A game's files Kavita can't show (an app, a virtual tabletop's assets) go
in its `extras/`, which Kavita leaves out.

## Adding files

Nothing is copied into the library directly. A batch is staged, classified in
a table and moved in by `media-stage`, which also writes each file's standard
metadata. Music is imported by `beet` instead.

1. Copy the files as they are into `media-staging/<batch>/`.
2. `ssh desk media-stage scan --hash /srv/media/staging/<batch>`
3. `ssh desk media-stage draft --lookup /srv/media/staging/<batch>`. It
   names films and shows from Wikidata, with their TMDB id, keeps the best
   copy of each and sets aside the rest, and anything already filed.
   Music instead: `media-stage group`, then `beet stage-review`, which files
   every album MusicBrainz is sure of and that isn't already in the library,
   and afterwards `beet stage-audit`, which checks each filed track against
   the original file.
4. Fill in and correct `media-staging/<batch>.tsv`. Its `new` column is the
   path in the library; `skip` leaves a file in staging, `discard` deletes
   it, `trash` moves it to `media-staging/trash/<batch>/`.
5. `ssh desk media-stage check /srv/media/staging/<batch>`
6. What isn't certain goes to the Media Filing Review page (Claude publishes
   it), and waits there for a person to decide.
7. `ssh desk media-stage apply /srv/media/staging/<batch>`
8. `media-stage lint`, then `media-stage close /srv/media/staging/<batch>`
   once nothing is left in staging.

Claude Code on desk and the Mac has this as its `media-share` skill, and runs
every step except the decisions on the review page.

`media-stage --help` has the details. The full procedure is "Filing a batch"
in docs/desktop-migration.md. Renaming or deleting inside the library is done
on desk.

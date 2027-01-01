# Music

Drop `.mp3` files here. The now-playing pill shows a cleaned name:
`Artist - Title.mp3` and downloader-style `Artist_-_Title_1234567.mp3` both work.
Underscores become spaces, a trailing download id (5+ digits after `_`) is
dropped, bracketed site tags like `(hitmos.fm)` / `[muzmo.ru]` are stripped, and
the first ` - ` splits the line into `Artist — Title`. A name without a
separator is shown as-is. ID3 tags are not read.

The tracks are personal/local: `.gitignore` excludes `*.mp3` and their
`*.mp3.import` sidecars in this folder, so they are not published. The folder
itself and this README stay in the repo; an empty folder means the game simply
runs without background music.

The shell scans this folder on boot, shuffles the tracks and plays them outside
matches. Press `N` (or gamepad `Y`) for the next track; the pill shows `N` or `Y`
for the last input device (mouse/keyboard vs gamepad). The shortcut is ignored
while typing or rebinding a key, and while the Game Plan is open.
New files are picked up on the next launch (the editor imports them first).
Exported builds include the mp3 files that are present when the export is made.

# Minicine test driver protocol

Every Minicine has a driver mode that the integration suite talks to, so the suite is written once and runs against
all five apps:

| Platform | Command | Player |
|---|---|---|
| macOS | `macos/.build/release/Minicine --driver` | IINA (mpv if IINA isn't installed) |
| Windows, Linux | `minicine-cli --driver` (`core/Minicine.Cli`) | mpv.net or mpv |
| iPhone (Simulator) | `run.py --minicine ios`: a debug build launched with `MINICINE_DRIVER=<port>` | mpv, built in |
| Android (emulator or USB) | `run.py --minicine android`: a debug build that finds `cache/driver/port` | mpv, built in |

The driver reads one JSON object per line on stdin and answers each with one JSON object on stdout, in order. A
request may carry an `"id"`, which is copied into its reply. Every reply has `"ok"`. The driver never opens Minicine's
window.

The phone apps speak the same lines over a local TCP port instead of stdin (the Simulator shares the Mac's network;
Android goes through `adb forward`), with the real app on screen. Under test they use a scratch library (`tmp/minicine-driver`
in the iOS container, `cache/driver` in the Android app's external folder) that `run.py` fills and removes, so the
library already on that device is never touched. Paths in requests and replies are paths on the device; `hello` gives
the library folder as `root`. The Android emulator's network is private, so `run.py` announces the phone to the Mac
itself (a relay to a forwarded port) and gives the phone the Mac's address (`addr`, `peer-address`).

On a computer the driver refuses to start without **`MINICINE_DATA`**, a scratch folder that holds its own library cache, state, settings and
player socket, so a test run can never touch the real library or a player someone is watching. Other environment:
`MINICINE_DIRS` (folders to scan, `:`-separated, `;` on Windows), `MINICINE_PLAYER_ARGS` (player flags in place of full
screen, such as `--vo=null --ao=null` or `--mpv-mute=yes`), `MINICINE_WATCH_LATER` (macOS: where resume points are read).

## Commands

| `cmd` | Arguments | Reply |
|---|---|---|
| `hello` | | `platform` (`macos`, `windows`, `linux`, `ios`, `android`), `player`, `go2tv` (path or null); phones: `root` |
| `library` | | waits for the first scan; `items`: `path`, `title`, `kind`, `resume`, `watched`, `played`, `audio`, `sub` (the chosen track numbers, null = file default / off); phones add `size` and `remote` (true for a video that is on a paired Mac and plays from there; its `path` is `minicine-remote://<peer>/<id>/<name>`, which `item`, `play` and `player` take and return) |
| `item` | `path` | `item` (as above) |
| `set-resume` | `path`, `seconds` | writes the player's resume point for that file, as stopping part-way would |
| `play` | `path`, `fromStart` | starts it in the player |
| `player` | | `active`, `path`, `position`, `duration`, `paused`, `aid`, `sid` |
| `player-pause` / `player-seek` / `player-stop` | `to` (seek) | |
| `tvs` | `addresses` (optional) | sets the added addresses, searches, waits; `tvs`: `name`, `location`, `control` |
| `cast` | `path`, `tv` (a location from `tvs`) | starts Play on TV |
| `cast-status` | | `active`, `phase` (`preparing`, `waiting`, `started`), `state`, `transportStatus`, `position`, `duration`, `note`, `transcoding`, `line` (the bar's text) |
| `cast-pause` / `cast-skip` / `cast-stop` | `forward` (skip) | |
| `toasts` | | `toasts`: every message shown since start |
| `api` | `on` | turns the local API on or off (port from `MINICINE_API_PORT`); `running`, `port`, `error` |
| `devices` | | `device` (this Minicine's id), `awake` (macOS: held awake because a phone is playing from it), `code` (while pairing), `port`, `peers` (`id`, `name`, `nearby`), `jobs` (`title`, `incoming`, `move`, `done`, `total`, `state`: `running`, `finished`, `failed`, `line`) |
| `pair-start` / `pair-join` | `code` (join); Android: `addr` (`host:port`) | shows a pairing code / pairs with the nearby Minicine showing it (`peer`) |
| `peer-address` | `peer`, `addr` | Android: where a paired device is, when it can't be found by itself |
| `remote` | | phones: reads the paired Mac's library again; `items` (as `library`) for the videos that play from the Mac |
| `threads` | | Android: where each of Minicine's own threads is, for finding what a stuck test waits on |
| `show` | `tab`, `path`, `search`, `nudge` (iPhone: holds the shelves that many points into a scroll) | phones: puts a screen up (library or devices tab, a video's title page, search), for screenshots |
| `device-library` | `peer` | the paired device's `titles` (`title`, `type`, `size`, `ids`) and `free` space |
| `send` / `fetch` | `peer`, `move`, `paths` (send) or `ids` (fetch) | starts copying or moving videos to / from the paired device; follow it in `devices` |
| `quit` | | stops any cast and exits |

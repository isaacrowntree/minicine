# Reel test driver protocol

Every Reel has a driver mode that the integration suite talks to, so the suite is written once and runs against
all three apps:

| Platform | Command | Player |
|---|---|---|
| macOS | `macos/.build/release/Reel --driver` | IINA (mpv if IINA isn't installed) |
| Windows, Linux | `reel-cli --driver` (`core/Reel.Cli`) | mpv.net or mpv |

The driver reads one JSON object per line on stdin and answers each with one JSON object on stdout, in order. A
request may carry an `"id"`, which is copied into its reply. Every reply has `"ok"`. The driver never opens Reel's
window.

It refuses to start without **`REEL_DATA`**, a scratch folder that holds its own library cache, state, settings and
player socket, so a test run can never touch the real library or a player someone is watching. Other environment:
`REEL_DIRS` (folders to scan, `:`-separated, `;` on Windows), `REEL_PLAYER_ARGS` (player flags in place of full
screen, such as `--vo=null --ao=null` or `--mpv-mute=yes`), `REEL_WATCH_LATER` (macOS: where resume points are read).

## Commands

| `cmd` | Arguments | Reply |
|---|---|---|
| `hello` | | `platform` (`macos`, `windows`, `linux`), `player`, `go2tv` (path or null) |
| `library` | | waits for the first scan; `items`: `path`, `title`, `kind`, `resume`, `watched`, `played`, `audio`, `sub` (the chosen track numbers, null = file default / off) |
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
| `api` | `on` | turns the local API on or off (port from `REEL_API_PORT`); `running`, `port`, `error` |
| `quit` | | stops any cast and exits |

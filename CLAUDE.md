# Reel

A poster-wall browser for local video folders (default `~/Downloads`; override with `REEL_DIRS=a:b`). Playback is handed to IINA via `iina-cli --mpv-fs=yes`, so 10-bit / HEVC / HDR / Dolby Vision / MKV just work. No paid player.

- `server.ts`: Bun server on 127.0.0.1:7477. Scans → ffprobe (cached by path+size+mtime) → filename parse (movie / episode / clip) → JSON API. `public/index.html` is the whole UI (no build step).
- Thumbnails: **mpv** `--vo=image` (it tone-maps HDR/DV; plain ffmpeg gives washed-out frames), ffmpeg as fallback. Cached in `~/Library/Application Support/Reel/thumbs`.
- Resume / Continue Watching: reads IINA's mpv `watch_later` files (`~/Library/Application Support/com.colliderli.iina/watch_later/<MD5(path) uppercased>`, `start=` line).
- Optional artwork: if `TMDB_API_KEY` exists (env, or Doppler personal/prd), fetches posters/backdrops/overviews from TMDB (sends titles to TMDB). Without it, frame grabs are used.
- Files still downloading (zero-filled headers) fail ffprobe and are skipped until a later scan; `fs.watch` rescans 3s after changes.
- Clips with no year and under 40 min are "Other videos", not movies.
- `./install.sh`: LaunchAgent `com.isaacrowntree.reel` (log `~/Library/Logs/reel.log`) + `~/Applications/Reel.app` (Chrome `--app` window, own profile). After editing `server.ts`: `launchctl kickstart -k gui/$(id -u)/com.isaacrowntree.reel`.

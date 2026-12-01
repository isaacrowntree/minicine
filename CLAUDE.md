# Reel

Native macOS (SwiftUI, macOS 15+) poster-wall browser for local video folders. Default folder `~/Downloads`; add more in Settings (⌘,). Playback is handed to IINA via `iina-cli --mpv-fs=yes`, so 10-bit / HEVC / HDR / Dolby Vision / MKV just work. No paid player, no server.

Build: `./build.sh install` → `~/Applications/Reel.app` (SPM release build, bundle assembled by the script, ad-hoc signed). A rebuild may re-trigger the macOS "access Downloads" prompt because the ad-hoc signature changes.

- `Sources/Reel/Library.swift`: scan (FileManager, skips packages like `.rtfd`) → ffprobe (cached by path+size+mtime) → filename parse → `Title`s (shows group their episodes). FSEvents rescans 3s after changes. Resume points refresh when the app becomes active.
- `Models.swift`: `Parser` (movie / episode / clip). Clips with no year and under 40 min are "Other videos". Files still downloading (zero-filled headers) fail ffprobe and appear once complete.
- `Images.swift`: thumbnails with **mpv** `--vo=image` (tone-maps HDR/DV; plain ffmpeg gives washed-out frames), ffmpeg fallback incl. a frame at 3s for truncated files.
- Metadata: **Cinemeta** (`v3-cinemeta.strem.io` catalog search → `/meta/{movie|series}/{imdb}.json`), free, no key. Images from `images.metahub.space` (background/large, poster/medium, logo/medium). Sends titles only. TMDB was dropped; the `Meta.tmdbTitle` field name is legacy (holds the Cinemeta name).
- Resume / Continue Watching: IINA's mpv `watch_later` files (`~/Library/Application Support/com.colliderli.iina/watch_later/<MD5(path) uppercased>`, `start=` line).
- Data: `~/Library/Application Support/Reel/` (`library-cache.json`, `state.json`, `thumbs/`, `art/`).
- Keyboard: arrows move between cards, Return opens, `/` searches, Esc closes. ⌘R rescans.
- Git history has the earlier Bun + web UI version (`server.ts`, `public/index.html`).

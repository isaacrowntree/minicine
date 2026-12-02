# Reel

Repo layout: `macos/` (Swift app, IINA), `core/` (C# library shared by Windows + Linux: scan, parse, track rules, Cinemeta, mpv IPC; `Reel.Cli` for checks), `windows/` (WPF), `linux/` (GTK4 + libadwaita via Gir.Core), `docker/` (build image; Windows/Linux are built in Docker, no GitHub Actions: no minutes left). Core mirrors the Swift logic: `reel-cli --dump-tracks DIR` must print the same picks as `macos/.build/release/Reel --dump-tracks DIR`.

## macOS app

Native macOS (SwiftUI, macOS 15+) poster-wall browser for local video folders. Default folder `~/Downloads`; add more in Settings (⌘,). Playback is handed to IINA via `iina-cli --mpv-fs=yes`, so 10-bit / HEVC / HDR / Dolby Vision / MKV just work. No paid player, no server.

Build: `macos/build.sh install` (XcodeGen → xcodebuild, which extracts the App Intents metadata Siri/Shortcuts need; `Package.swift` stays for `swift build` and the tests) → `~/Applications/Reel.app` (SPM release build, bundle assembled by the script, ad-hoc signed). A rebuild may re-trigger the macOS "access Downloads" prompt because the ad-hoc signature changes.

- `Sources/Reel/Library.swift`: scan (FileManager, skips packages like `.rtfd`) → ffprobe (cached by path+size+mtime) → filename parse → `Title`s (shows group their episodes). FSEvents rescans 3s after changes. Resume points refresh when the app becomes active.
- `Models.swift`: `Parser` (movie / episode / clip). Clips with no year and under 40 min are "Other videos". Files still downloading (zero-filled headers) fail ffprobe and appear once complete.
- `Images.swift`: thumbnails with **mpv** `--vo=image` (tone-maps HDR/DV; plain ffmpeg gives washed-out frames), ffmpeg fallback incl. a frame at 3s for truncated files.
- Metadata: **Cinemeta** (`v3-cinemeta.strem.io` catalog search → `/meta/{movie|series}/{imdb}.json`), free, no key. Images from `images.metahub.space` (background/large, poster/medium, logo/medium). Sends titles only. TMDB was dropped; the `Meta.tmdbTitle` field name is legacy (holds the Cinemeta name).
- `Player.swift`: IINA is launched with `--mpv-input-ipc-server=~/Library/Application Support/Reel/mpv.sock` (path must stay < 104 chars) and driven over mpv JSON IPC: one reused player (`loadfile … replace`), live position, watched at ≥92% or EOF, auto-play next episode, Now Playing bar, Reel re-activates when the player closes. Each bare `iina-cli` call starts a separate IINA process; the socket is what lets Reel reuse one.
- `TrackPicker.swift`: audio/subs chosen per file and applied by setting `aid`/`sid` after `file-loaded`. Defaults: Japanese audio present → Japanese + full English subs (skips forced / signs & songs, ignores default flags); other non-English or unlabelled audio → full English subs; English → file defaults. Overrides (in the detail screen, or made in IINA while playing) are saved per *track pattern* (`Item.trackSignature`: each track's type/lang/title/forced) and per show; pattern rules win. `Reel --dump-tracks [folder]` prints the picks for every file.
- Testing: `REEL_DIRS=a:b .build/release/Reel` scans only those folders (not saved). Never drive tests with keystrokes or touch `mpv.sock` while Isaac may be watching: the socket is the live player.
- Resume / Continue Watching: IINA's mpv `watch_later` files (`~/Library/Application Support/com.colliderli.iina/watch_later/<MD5(path) uppercased>`, `start=` line).
- Data: `~/Library/Application Support/Reel/` (`library-cache.json`, `state.json`, `thumbs/`, `art/`).
- Voice: `Intents.swift` (App Intents: play / continue / open / search / pause / next / stop, `TitleEntity`, Siri phrases) and `reel://` links (`Links.handle`). Both go through `Shared.library`.
- Motion: `Motion.swift` (springs, tilt, reveal, stagger, glass, ambient colour, `Flight` zoom). Animations run once per item per session (`Shown`), so returning to the app never replays them. `REEL_DEMO=1 REEL_SLOWMO=4` plays a scripted tour for recordings; `--render-home` / `--render-detail` draw screens offscreen (`reelStatic`).
- Folders: none are assumed. First launch shows `OnboardingView` (suggests Downloads/Movies, or any folders); Settings → Folders adds, changes, shows and removes them (`Library.addFolders/replaceFolder/removeFolder`). An install from before that question keeps Downloads. Windows/Linux: empty screen has "Choose Folders…".
- Offline: metadata (ratings, descriptions, cast, episode names), backdrops, logos, posters, frame thumbnails and episode stills are all on disk; stills are prefetched for the episodes you have.
- Motion check: `tools/record-zoom.sh` records the details zoom at 60 fps (ScreenCaptureKit, background window) and prints per-transition jumps and stalls. Run it after touching the zoom.
- Trailers: `Trailer.swift` (YouTube IFrame API in a WKWebView, no-cookie host, origin isaacrowntree.com; pauses when the window is occluded). IDs from Cinemeta `trailers`. Banner auto-plays muted after `TrailerSettings.bannerDelay`, on by default (`bannerTrailers`); not while details are open, IINA is playing, the app is inactive or the banner is scrolled away.
- Right-click: play / from start / mark watched / Show in Finder / Move to Trash (whole release folder if it holds no other videos).
- Keyboard: arrows move between cards, Return opens, `/` searches, Esc closes. ⌘R rescans.
- Git history has the earlier Bun + web UI version (`server.ts`, `public/index.html`).

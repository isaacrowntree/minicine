# Minicine

[![license: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![docs and downloads](https://img.shields.io/badge/docs-downloads-E8B44C.svg)](https://isaacrowntree.com/minicine/)
[![release](https://img.shields.io/github/v/release/isaacrowntree/minicine)](https://github.com/isaacrowntree/minicine/releases/latest)

**A poster-wall browser for the videos already on your computer, for macOS, Windows and Linux.** Choose the folders where your videos live (it asks on first launch) and your films and shows look the way a streaming service shows them: backdrops, title logos, descriptions, episode lists, progress bars and a Continue watching row. Press Play and the file opens in a real video player (IINA on the Mac, mpv elsewhere), so 10-bit, HEVC, HDR, Dolby Vision and MKV files just play. **MIT licensed.**

**Why Minicine:** it's for getting what you download, from BitTorrent or anywhere else, into a shape you can actually watch, on the one device you carry: preview a title and switch to the next without digging through Finder, File Explorer, VLC or a media library. It's all there, it looks good, and it just works. Plex and Jellyfin assume a server at home and several screens around it; if you're a traveller or a digital nomad you want your laptop to be the library and your phone to play from it or take a film along, device to device, and nothing else makes that easy. Minicine does: no server, no account, and a proper library made for the plane (open it before you board and everything's there), and Mac and phone talk over Wi-Fi with no internet or router. It's built on the best of the best: IINA and mpv play, ffprobe reads the files, Cinemeta names them, go2tv casts and yt-dlp finds trailers, and Minicine makes them work together. Free, open source (MIT) and infinitely customisable.

### ▶ [Docs and downloads](https://isaacrowntree.com/minicine/)

[![Opening a title: the card's artwork grows out of its row into the details page, whose description, cast and audio and subtitle choices settle in around it](docs/zoom-2.gif)](https://isaacrowntree.com/minicine/)

*Opening a title: the card's artwork grows into the details page. The library is a set of placeholder files named after public-domain and freely licensed films (`docs/demo/make-demo-library.sh`); artwork comes from Cinemeta.*

![Minicine's home screen: a banner for Pioneer One with its title logo, a Resume S1 · E3 button, and rows of film and show cards with progress bars](docs/screenshots/macos-home.png)

## What it does

- **Finds and names your videos.** Release-style names such as `Show.Name.S01E05.1080p.WEB.x265.mkv` or `[Group] Show Name - 05 [1080p].mkv` become "Show Name · S1 · E5", grouped into shows. Films get their title and year. Phone clips and screen recordings go to "Other videos".
- **Artwork and descriptions without an account.** Titles are looked up on [Cinemeta](https://v3-cinemeta.strem.io) (free, no API key): backdrops, title logos, ratings, cast, and episode names and descriptions. Only titles are sent; files never leave your computer. A file whose year doesn't match a result gets a frame from the video instead of someone else's poster.
- **Reads what's actually in each file** with ffprobe: 4K, HDR10, HLG, Dolby Vision, 10-bit, 5.1/7.1, and every audio and subtitle track.
- **Picks your audio and subtitles.** Anime plays in Japanese with the full English subtitles, even when the file defaults to the English dub or to a "Signs & Songs" track. Other non-English films get full English subtitles. Change either on a title's page (or in the player while it plays) and Minicine uses your choice for every file with the same set of tracks, which in practice means the rest of that release or series.
- **Works with the player instead of around it.** Minicine talks to the player over mpv's control socket (IINA is built on mpv; without IINA the Mac app runs mpv directly): one player window is reused, progress bars move while you watch, a title is marked watched at 92% or at the end, the next episode starts automatically, and a Now Playing bar in Minicine can pause, seek or skip.
- **Tidies up.** Right-click to mark something watched, show it in the file manager, or move it (and its release folder) to the Trash.
- **The minicine command (macOS, Windows, Linux).** `minicine play pioneer one`, `minicine pause`, `minicine status`, `minicine cast metropolis --tv "Living Room"`: control the running app from scripts, launchers, Stream Deck buttons, voice tools and AI assistants. Off until you turn it on in Settings → Control from other apps (which also puts `minicine` on your PATH). It talks to Minicine over a private Unix socket or named pipe that only your account can open, never the network. Every command and reply is in [`api/README.md`](api/README.md), generated from the contract [`api/openapi.json`](api/openapi.json).
- **Voice (macOS) and links (all).** Siri, Shortcuts and Spotlight know Minicine's actions: "Play Pioneer One in Minicine", "Continue watching in Minicine", "Search Minicine", "Pause Minicine", "Next episode in Minicine". On every platform, `minicine://` links do the same: `minicine://play?title=metropolis`, `minicine://open?title=…`, `minicine://search?q=…`, `minicine://continue`, `minicine://pause`, `minicine://next`, `minicine://stop`.
- **Trailers.** After a few seconds on the banner, the artwork fades into the title's trailer, muted, like Netflix (Settings turns it off). A title's page has a Trailer button when Cinemeta knows its trailer; on the Mac the page also fades into it. Trailers stream from YouTube's privacy-enhanced player only when shown, and pause when Minicine's window is hidden.
- **Recaps and season trailers.** A show's page lists YouTube recaps of the season before the one you're up to, and trailers for your current season, found with [yt-dlp](https://github.com/yt-dlp/yt-dlp) (no API key). You choose which to watch; nothing is picked for you.
- **Play on TV (macOS, Windows, Linux).** Sends a title or any episode to a smart TV over DLNA through [go2tv](https://github.com/alexballas/go2tv), the way IINA does the playing. The original file plays on the TV (HDR intact) with Minicine's subtitle choice, as plain text. TVs play a file's default audio, so a different chosen track (Japanese) is made the default in a clone of an MKV with `mkvpropedit`: on APFS (macOS) and btrfs or XFS (Linux) the clone takes no extra disk space, and seeking, resume and subtitles still work. Where a clone isn't possible (Windows, other file systems), Minicine re-streams that audio without seeking or subtitles, or tells you to pick the track with the TV's remote; it never makes a full copy. Minicine reads the TV's own state over UPnP: a "waiting" hint (accept the connection on the TV), live position, pause/seek/stop, resume, and a clear message when the TV can't be reached or refuses. TVs are found on the network or added by address. `tests/fake-tv/` is a DLNA TV in Docker for testing without one; `Minicine --cast-test <title> <TV address>` checks a real one.
- **Take it with you (macOS, iPhone and Android).** Pair Minicine on your Mac with Minicine on your phone once, by scanning a code. After that, right-click a film or show and choose Send, or browse the other device's library and bring something over, as a copy or a move. It goes directly between the two over Wi-Fi with no internet and no router (on a plane, Wi-Fi just has to be switched on; with an Android phone, turn on its hotspot and join it from the Mac), encrypted with a key only your paired devices hold. The artwork, episode names, your audio and subtitle choice and the place you stopped watching travel with the file, so you carry on where you left off on whichever device has battery. Minicine shows the size and the room on the other device before it starts, an interrupted transfer carries on from where it stopped, and a move only removes the original once the other device has the whole file.
- **Or leave it on the Mac and just watch (iPhone and Android).** At home, the phone shows your Mac's whole library beside its own, with a small laptop mark on what lives there. Press Play and it plays from the Mac over Wi-Fi, the original file with nothing converted and nothing copied, over the same encrypted pairing. Where you stopped and what you've watched go back to the Mac, and the Mac keeps itself awake while you watch. Keep puts a copy on the phone for the trip. Minicine has to be open on the Mac, with both on the same network.
- **Details.** The IMDb rating links to IMDb; cast, director and writer names show a card with their photo and an IMDb link on hover. Writers, country, awards, status, and episode air dates and ratings. Genre rows on Home, Movies and Shows; search matches genres and people too.
- **Feels like a streaming app.** On the Mac, a card's artwork grows into the details panel and back, cards tilt toward the pointer, the banner rotates through featured titles with a slow drift, and each title tints the page with its own colour. Reduce Motion turns the movement off.

| A show | A film |
|---|---|
| ![Pioneer One's page: logo, Continue S1 · E3, cast and genres, audio and subtitle pickers, and a list of six episodes with names, descriptions and watched ticks](docs/screenshots/macos-show.png) | ![Night of the Living Dead's page: logo, 4K HDR10 10-bit 5.1 badges, description, cast, director, audio and subtitle pickers](docs/screenshots/macos-film.png) |

![The Linux app: the same home screen with a Metropolis banner, in a GNOME window](docs/screenshots/linux-home.png)

## Platforms

| | UI | Player | Prebuilt download |
|---|---|---|---|
| **macOS** 15+ | SwiftUI (`macos/`) | [IINA](https://iina.io) | Not yet: build it yourself (below). An unsigned app would be blocked by Gatekeeper. |
| **iPhone, iPad** (iOS 18+) | SwiftUI (`ios/`) | mpv, built in ([MPVKit](https://github.com/mpvkit/MPVKit)) | Not yet: build it with Xcode (below). |
| **Android** (8+) | Kotlin, Compose (`android/`) | mpv, built in (libmpv) | Not yet: build the APK (below). |
| **Windows** 10/11 | WPF (`windows/`) | [mpv.net](https://github.com/mpvnet-player/mpv.net) or [mpv](https://mpv.io) | [Releases](https://github.com/isaacrowntree/minicine/releases) (unsigned: SmartScreen asks once) |
| **Linux** | GTK 4 + libadwaita (`linux/`) | [mpv](https://mpv.io) | [Releases](https://github.com/isaacrowntree/minicine/releases) |

The Windows and Linux apps share one C# library (`core/`) for scanning, naming, track choice, artwork and player control. It mirrors the Swift code in `macos/`, and the tests check that both pick the same tracks for the same files.

All three need **ffmpeg** (for ffprobe and thumbnails) and an mpv-based player.

## Building

### macOS

```sh
brew install ffmpeg mpv xcodegen && brew install --cask iina
brew install yt-dlp mkvtoolnix && brew install --cask go2tv   # optional: recaps, Play on TV (+ Japanese audio on TVs)
macos/build.sh install        # builds Minicine.app into ~/Applications
```

Needs Xcode 16 or later. The build goes through Xcode (XcodeGen writes the project from `macos/project.yml`) because that's what registers Minicine's actions with Siri and Shortcuts; `swift build` in `macos/` also works for a quick check. mpv is used for HDR-correct thumbnails; IINA plays.

### iPhone and iPad

```sh
ios/build.sh device     # builds, signs with your Apple Development team and installs on the connected iPhone
ios/build.sh sim        # or runs it in the booted iOS Simulator
```

Needs Xcode and XcodeGen, and (for a real device) an Apple ID added in Xcode → Settings → Accounts. The phone's library is Minicine's own folder: videos arrive from Minicine on your Mac, or you can copy them in with the Files app or a cable.

### Android

```sh
android/build.sh install    # builds the APK and installs it on the connected phone (USB debugging on)
```

Needs JDK 17 and the Android SDK. Same app as the iPhone one: your library, mpv playback with the same audio and subtitle picks, and copy or move to and from Minicine on your Mac. One difference: Android can't talk to a Mac without a network, so on a plane turn on the phone's hotspot and join it from the Mac. You can also copy videos in over USB, into `Android/data/com.isaacrowntree.minicine/files`. The transfer protocol is described at the top of `macos/Sources/Minicine/Transfer.swift`.

Both phone apps run the same integration suite as the desktop ones: `python3 tests/integration/run.py --minicine ios` (booted Simulator) or `--minicine android` (running emulator).

### Windows and Linux, with Docker (any OS)

```sh
docker build -t minicine-build docker/
docker run --rm -v "$PWD:/src" -v minicine-nuget:/root/.nuget minicine-build ./docker/build.sh
```

Results land in `dist/`: zips for Windows and tarballs for Linux, each for x64 and arm64. See [`windows/README.md`](windows/README.md) and [`linux/README.md`](linux/README.md) for building without Docker, runtime packages and where data is kept.

## Tests

```sh
tests/run.sh
```

Generates small test videos whose audio and subtitle layouts copy common release patterns (dub-first anime, "Signs" before "Dialogue", unlabelled audio, many subtitle languages), then checks that the shared core and, on a Mac, the macOS app make exactly the picks in [`tests/expected-picks.txt`](tests/expected-picks.txt). It also runs the core's unit tests (name parsing, track rules, artwork matching). Needs Docker or a .NET 10 SDK, plus ffmpeg.

### Integration tests: the player and Play on TV

```sh
python3 tests/integration/run.py                                                     # macOS: the Mac app, IINA
docker run --rm -v "$PWD:/src" minicine-build python3 tests/integration/run.py           # Linux: minicine-cli, mpv
python3 tests/integration/run.py                                                     # Windows: minicine-cli, mpv.net (needs the .NET SDK)
```

One suite, standard-library Python, for all three platforms. It drives Minicine through its test driver ([`tests/integration/PROTOCOL.md`](tests/integration/PROTOCOL.md)) in a scratch data folder, so the real library, settings and player are never touched, and casts only to a fake DLNA TV ([`tests/fake-tv/fake_tv.py`](tests/fake-tv/fake_tv.py)) that behaves like a real one: a start delay, an advancing position, pause, seek, stop from its remote, refusing a file, going silent. It checks that the player gets the chosen tracks, reports progress, pauses, marks a file watched and starts the next episode; and that Play on TV finds the TV, waits, plays, pauses, skips, stops, resumes, sends plain-text subtitles and Japanese audio, marks a film watched at its end, and says why when the TV refuses or can't be reached. On a Mac the player tests open IINA muted for half a minute, and are skipped while the display sleeps. Needs ffmpeg, and go2tv for the TV tests.

## Privacy

Minicine sends titles to Cinemeta for artwork and details, and actors', directors' and writers' names to IMDb's suggestion service for their photos when you hover over them. The empty screen's backdrop comes from Cinemeta's top lists. Trailers play from YouTube's privacy-enhanced (no-cookie) player, and recaps are found with yt-dlp searches on YouTube. Files, paths and anything else about your library stay on your computer: the library cache, thumbnails, what you've watched and your track choices. There are no accounts, analytics or telemetry, and the minicine command listens on no network port.

## Credits

[IINA](https://iina.io) and [mpv](https://mpv.io) do the playing, [FFmpeg](https://ffmpeg.org) reads the files, and [Cinemeta](https://v3-cinemeta.strem.io) with [metahub](https://images.metahub.space) provides artwork and descriptions.

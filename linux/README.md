# Minicine for Linux

GTK 4 + libadwaita app (C#, [Gir.Core](https://gircore.github.io/) 0.7) on top of `core/Minicine.Core`, which does all the
scanning, parsing, artwork, track choice and mpv control. Same look as the macOS app, GNOME conventions: header bar
with tabs, search (`/`, Ctrl+F), a main menu (Rescan Ctrl+R, Preferences Ctrl+comma, Keyboard Shortcuts, About), detail
pages pushed on an `AdwNavigationView`, `AdwAlertDialog` for Move to Trash, `AdwPreferencesDialog`, toasts. Playback is
**mpv** over its JSON IPC socket (one reused player window; Now Playing bar in Minicine).

## Features

- **Home**: a banner (the title to continue, else the newest) over rows: Continue watching, Recently added, Shows,
  Movies, 4K & HDR, up to five genre rows, Other videos. After 4.5 s the banner fades into the title's trailer,
  muted, with an unmute button (Preferences → Play trailers in the banner; never while a title's page is open, a
  video plays, the window isn't active or the banner is scrolled away).
- **Movies / Shows / Other videos**: genre strips, then everything as a grid.
- **Search** matches titles, file names, genres, cast, directors and writers.
- **A title's page**: artwork tinted with its colour, logo, Play / From the start / **Trailer** (plays over the
  artwork with sound) / "…" (watched, Play on TV, Show in Files, Move to Trash). An **IMDb 7.8 ↗** badge opens it on
  IMDb. Facts: Cast, Director and Writers (hover a name for a card with their photo, what they're known for and
  Open on IMDb), Genres, Status or Released, Country, Awards, video and file. Audio and subtitle pickers.
- **Shows**: "Recaps & trailers" from YouTube (recaps of the previous season, trailers for this one; needs
  `yt-dlp`), and episodes with stills, air dates, ★ ratings and a Play on TV button each.
- **Loading**: the home screen's shape in pulsing placeholders until the first scan finishes.
- **Empty screens** (no folders, no videos, no results) with a popular film's backdrop behind the first two.
- **minicine:// links** (`minicine://play?title=…`, `open`, `search?q=…`, `continue`, `pause`, `next`, `stop`), handled by
  the running Minicine; and the **`minicine` command** (`minicine play "pioneer one"`), allowed in Preferences → Control from
  other apps (off by default; this computer only). The app binary is the command; Preferences can link it into
  `~/.local/bin`.
- Play on TV, Now Playing bar, keyboard navigation, remembered audio/subtitle choices.

## Requirements (runtime)

- GTK ≥ 4.14 and libadwaita ≥ 1.5 (Ubuntu 24.04 / GNOME 46 or newer)
- `mpv` (playback and thumbnails), `ffmpeg` (provides `ffprobe`; thumbnail fallback)
- the SVG pixbuf loader for icons (`librsvg2-common`; present on any desktop install)
- `gio` (Move to Trash, part of GLib) and a file manager implementing `org.freedesktop.FileManager1` for Show in Files
- optional, for Play on TV: [go2tv](#play-on-tv) and `script` (util-linux, present everywhere)
- optional, for trailers: WebKitGTK 6 (`libwebkitgtk-6.0-4`; it brings `bubblewrap`, the sandbox WebKit needs) and
  GStreamer's codecs for YouTube (`gstreamer1.0-plugins-good gstreamer1.0-plugins-bad gstreamer1.0-libav`). Without
  WebKitGTK Minicine runs the same, just without trailers (Trailer links open in the browser instead).
- optional, for recaps and trailers on a show's page: `yt-dlp` (`sudo apt install yt-dlp`)

| Distro | Install |
|---|---|
| Ubuntu / Debian | `sudo apt install libgtk-4-1 libadwaita-1-0 librsvg2-common mpv ffmpeg` (trailers: `libwebkitgtk-6.0-4`) |
| Fedora | `sudo dnf install gtk4 libadwaita librsvg2 mpv ffmpeg` (ffmpeg/mpv from RPM Fusion) |
| Arch | `sudo pacman -S gtk4 libadwaita librsvg mpv ffmpeg` |

The published build is self-contained (.NET runtime included). Without `--self-contained` you also need the .NET 10 runtime.

## Play on TV

Right-click a card or an episode (or the "…" button on a title's page) → **Play on TV** lists the TVs (DLNA / UPnP
media renderers) on your network. Pick one and the video plays there, with the subtitles Minicine would choose (when the subtitles go to the TV, you pick a non-default audio track with the TV remote; the bar says which).
A bar at the bottom shows what the TV is doing, with back 10 s, pause, forward 30 s and Stop. Minicine resumes where you
left off, marks the video watched near the end, and holds a sleep inhibitor (`systemd-inhibit`) while the TV plays
from this computer. The first time, the TV may ask whether to allow this computer: choose Allow.

It uses [go2tv](https://github.com/alexballas/go2tv), a free app. Download the Linux build for your CPU (amd64 or arm64) from
https://github.com/alexballas/go2tv/releases/latest, extract it, and install the `go2tv` binary:

```sh
install -Dm755 path/to/extracted/go2tv ~/.local/bin/go2tv
```

Minicine finds it in `~/.local/bin` or `/opt/go2tv` straight away, or anywhere on `PATH` after a restart. If a TV isn't
found (some VPNs, such as Cloudflare WARP, block discovery), add its IP address in Preferences → TVs. go2tv's output for
the last cast is in `~/.local/share/minicine/cast/go2tv.log`.

## Build

### With Docker (any OS; how it's built from the Mac)

From the repo root:

```sh
docker build -t minicine-build docker/
docker run --rm -v "$PWD:/src" -v minicine-nuget:/root/.nuget minicine-build \
  dotnet publish linux/Minicine.Linux -c Release -r linux-x64 --self-contained
docker run --rm -v "$PWD:/src" -v minicine-nuget:/root/.nuget minicine-build \
  dotnet publish linux/Minicine.Linux -c Release -r linux-arm64 --self-contained
```

Output: `linux/Minicine.Linux/bin/Release/net10.0/<rid>/publish/` (run `minicine` in it). An arm64 Docker host
cross-publishes linux-x64 fine (managed code; the apphost comes from the runtime pack), no emulation needed.

### Without Docker

Install the .NET 10 SDK, then from the repo root:

```sh
dotnet publish linux/Minicine.Linux -c Release -r linux-x64 --self-contained   # or linux-arm64
```

Install for your user:

```sh
mkdir -p ~/.local/lib/minicine ~/.local/bin ~/.local/share/applications
cp -r linux/Minicine.Linux/bin/Release/net10.0/linux-x64/publish/* ~/.local/lib/minicine/
ln -sf ~/.local/lib/minicine/minicine ~/.local/bin/minicine
cp linux/com.isaacrowntree.Minicine.desktop ~/.local/share/applications/
```

`com.isaacrowntree.Minicine.desktop` registers `minicine://` links (`MimeType=x-scheme-handler/minicine`); run
`update-desktop-database ~/.local/share/applications` after copying it. A second launch with a link hands it to the
running Minicine (GApplication `open`).

For development: `dotnet run --project linux/Minicine.Linux`.

## Where data lives

`$XDG_DATA_HOME/minicine` (default `~/.local/share/minicine`; `MINICINE_DATA` overrides it):

- `settings.json`: library folders (default: your XDG Downloads folder), autoplay, player path, TV addresses
- `state.json`: played / watched, remembered audio/subtitle rules (per track pattern and per show)
- `library-cache.json`: ffprobe results and Cinemeta metadata; `art/` (backdrops, logos, episode stills), `thumbs/` (frames)
- `watch_later/`: mpv resume points
- `minicine-mpv.sock`: mpv's IPC socket (in `$XDG_RUNTIME_DIR` when set)

`MINICINE_DIRS=/a:/b minicine` scans only those folders for that run; they are not saved to `settings.json`.

## Code

`Minicine.Linux/`: `Program.cs` (app, CSS, app actions and accelerators), `MainWindow.cs` (header, tabs, browse pages,
arrow-key navigation across rows, search, window actions, Move to Trash), `Card.cs`, `Hero.cs`, `DetailPage.cs`
(tracks, facts, recaps, episodes, trailer over the artwork), `PersonCard.cs` (cast/crew hover cards), `Trailer.cs`
(WebKitGTK web view for YouTube; optional at run time), `Placeholders.cs` (loading skeleton, backdrop behind empty
screens), `NowPlaying.cs`, `CastingBar.cs` (Play on TV), `Menus.cs`, `Preferences.cs`, `Shortcuts.cs`, `Images.cs` (async decode,
scaled `GdkTexture` cache), `style.css` (embedded). The `Library` is created on the GTK main thread under GLib's
`SynchronizationContext` (`RunWithSynchronizationContext`), so `Library.Changed` and awaits land on the UI thread.
Pages update cards in place when only their state changes and rebuild only when the set of titles changes.

## Testing (headless, in Docker)

`linux/test/screenshot.sh` (Xvfb + ImageMagick screenshot; xdotool for hover) and `linux/test/playback.sh` (generated
two-episode show; checks over mpv's socket that Japanese audio + full English subs are picked (aid=2, sid=2), that
seeking near the end auto-plays episode 2, and that episode 1 is marked watched). Usage is in each script's header.
Hidden test flags: `--open-details <search>` (with `--play-trailer`), `--play-first`, `--tab movies|shows|videos`, `--search <q>`, `--no-focus`.
Under Xvfb mpv picks a working video output by itself (`sdl` in the image); the container has no sound card, so the
test writes `ao=null` to mpv's config to keep the audio track selected. bubblewrap can't run inside Docker, so
trailers turn themselves off there unless `WEBKIT_DISABLE_SANDBOX_THIS_IS_DANGEROUS=1` is set (tests only).

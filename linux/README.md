# Reel for Linux

GTK 4 + libadwaita app (C#, [Gir.Core](https://gircore.github.io/) 0.7) on top of `core/Reel.Core`, which does all the
scanning, parsing, artwork, track choice and mpv control. Same look as the macOS app, GNOME conventions: header bar
with tabs, search (`/`, Ctrl+F), a main menu (Rescan Ctrl+R, Preferences Ctrl+comma, Keyboard Shortcuts, About), detail
pages pushed on an `AdwNavigationView`, `AdwAlertDialog` for Move to Trash, `AdwPreferencesDialog`, toasts. Playback is
**mpv** over its JSON IPC socket (one reused player window; Now Playing bar in Reel).

## Requirements (runtime)

- GTK ≥ 4.14 and libadwaita ≥ 1.5 (Ubuntu 24.04 / GNOME 46 or newer)
- `mpv` (playback and thumbnails), `ffmpeg` (provides `ffprobe`; thumbnail fallback)
- the SVG pixbuf loader for icons (`librsvg2-common`; present on any desktop install)
- `gio` (Move to Trash, part of GLib) and a file manager implementing `org.freedesktop.FileManager1` for Show in Files

| Distro | Install |
|---|---|
| Ubuntu / Debian | `sudo apt install libgtk-4-1 libadwaita-1-0 librsvg2-common mpv ffmpeg` |
| Fedora | `sudo dnf install gtk4 libadwaita librsvg2 mpv ffmpeg` (ffmpeg/mpv from RPM Fusion) |
| Arch | `sudo pacman -S gtk4 libadwaita librsvg mpv ffmpeg` |

The published build is self-contained (.NET runtime included). Without `--self-contained` you also need the .NET 10 runtime.

## Build

### With Docker (any OS; how it's built from the Mac)

From the repo root:

```sh
docker build -t reel-build docker/
docker run --rm -v "$PWD:/src" -v reel-nuget:/root/.nuget reel-build \
  dotnet publish linux/Reel.Linux -c Release -r linux-x64 --self-contained
docker run --rm -v "$PWD:/src" -v reel-nuget:/root/.nuget reel-build \
  dotnet publish linux/Reel.Linux -c Release -r linux-arm64 --self-contained
```

Output: `linux/Reel.Linux/bin/Release/net10.0/<rid>/publish/` (run `reel` in it). An arm64 Docker host
cross-publishes linux-x64 fine (managed code; the apphost comes from the runtime pack), no emulation needed.

### Without Docker

Install the .NET 10 SDK, then from the repo root:

```sh
dotnet publish linux/Reel.Linux -c Release -r linux-x64 --self-contained   # or linux-arm64
```

Install for your user:

```sh
mkdir -p ~/.local/lib/reel ~/.local/bin ~/.local/share/applications
cp -r linux/Reel.Linux/bin/Release/net10.0/linux-x64/publish/* ~/.local/lib/reel/
ln -sf ~/.local/lib/reel/reel ~/.local/bin/reel
cp linux/com.isaacrowntree.Reel.desktop ~/.local/share/applications/
```

For development: `dotnet run --project linux/Reel.Linux`.

## Where data lives

`$XDG_DATA_HOME/reel` (default `~/.local/share/reel`; `REEL_DATA` overrides it):

- `settings.json`: library folders (default: your XDG Downloads folder), autoplay, player path
- `state.json`: played / watched, remembered audio/subtitle rules (per track pattern and per show)
- `library-cache.json`: ffprobe results and Cinemeta metadata; `art/` (backdrops, logos, episode stills), `thumbs/` (frames)
- `watch_later/`: mpv resume points
- `reel-mpv.sock`: mpv's IPC socket (in `$XDG_RUNTIME_DIR` when set)

`REEL_DIRS=/a:/b reel` scans only those folders for that run; they are not saved to `settings.json`.

## Code

`Reel.Linux/`: `Program.cs` (app, CSS, app actions and accelerators), `MainWindow.cs` (header, tabs, browse pages,
arrow-key navigation across rows, search, window actions, Move to Trash), `Card.cs`, `Hero.cs`, `DetailPage.cs`
(tracks, facts, episodes), `NowPlaying.cs`, `Menus.cs`, `Preferences.cs`, `Shortcuts.cs`, `Images.cs` (async decode,
scaled `GdkTexture` cache), `style.css` (embedded). The `Library` is created on the GTK main thread under GLib's
`SynchronizationContext` (`RunWithSynchronizationContext`), so `Library.Changed` and awaits land on the UI thread.
Pages update cards in place when only their state changes and rebuild only when the set of titles changes.

## Testing (headless, in Docker)

`linux/test/screenshot.sh` (Xvfb + ImageMagick screenshot; xdotool for hover) and `linux/test/playback.sh` (generated
two-episode show; checks over mpv's socket that Japanese audio + full English subs are picked (aid=2, sid=2), that
seeking near the end auto-plays episode 2, and that episode 1 is marked watched). Usage is in each script's header.
Hidden test flags: `--open-details <search>`, `--play-first`, `--tab movies|shows|videos`, `--search <q>`, `--no-focus`.
Under Xvfb mpv picks a working video output by itself (`sdl` in the image); the container has no sound card, so the
test writes `ao=null` to mpv's config to keep the audio track selected.

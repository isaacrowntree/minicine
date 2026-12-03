# Reel for Windows

A poster-wall browser for the videos in your folders (Downloads by default). It is the native Windows (WPF) version of the macOS app and uses the same core library (`core/Reel.Core`): scanning, artwork from Cinemeta, Continue Watching, and remembered audio and subtitle choices. Playback is handed to **mpv** or **mpv.net**, so 10-bit, HEVC, HDR, Dolby Vision and MKV all play.

## Requirements

- Windows 10 (1809 or later) or Windows 11, on x64 or ARM64. The .NET runtime is bundled, so you don't need to install it.
- **A player**: one of
  - mpv: `winget install mpv` (if that ID doesn't resolve on your machine, run `winget search mpv`)
  - mpv.net: `winget install mpv.net` (Reel uses it in preference to plain mpv when both are installed)
- **FFmpeg**, for `ffprobe`, which reads each file's length, resolution and tracks: `winget install Gyan.FFmpeg`

- **go2tv** (optional, for Play on TV): see [Play on TV](#play-on-tv).

Restart Reel after installing either one. It looks for the tools on `PATH`, in winget's `%LOCALAPPDATA%\Microsoft\WinGet\Links`, in scoop and chocolatey shims, in `Program Files\mpv` and `Program Files\mpv.net`, and next to `Reel.exe`. Reel only checks once per launch, which is why it needs the restart. To use another mpv-compatible player, pick its `.exe` in Settings → Player.

## Install

1. Download `Reel-windows-x64.zip`, or `Reel-windows-arm64.zip` for Snapdragon and other ARM PCs.
2. Unzip it anywhere, for example `%LOCALAPPDATA%\Programs\Reel`.
3. Run `Reel\Reel.exe`. You can pin it to Start or the taskbar.

### "Windows protected your PC" (SmartScreen)

The build isn't code-signed, so the first time you run it SmartScreen shows a blue "Windows protected your PC" box. Click **More info**, then **Run anyway**. Windows remembers that choice for this copy.

If Windows still blocks it, or you'd rather unblock the files before the first run: right-click the downloaded `.zip` → **Properties** → tick **Unblock** → **OK**, then unzip it. You can also do this in PowerShell:

```powershell
Get-ChildItem -Recurse .\Reel | Unblock-File
```

## Using it

| Key | Action |
| --- | --- |
| Arrow keys | Move between cards (Left/Right along a row, Up/Down between rows) |
| Enter | Play (Resume) the focused card or episode |
| Space or I | Open details |
| Esc | Close details, or clear the search |
| `/` or Ctrl+F | Search |
| F5 or Ctrl+R | Rescan folders |
| Ctrl+, | Settings |
| Shift+wheel, tilt wheel or sideways swipe | Scroll a row horizontally |
| Shift+F10 or the Menu key | Context menu for the focused card |

Right-click a card to play, play from the start, mark it as watched or unwatched, show it in Explorer, or move it to the Recycle Bin. For a release folder (one that isn't a library root) that holds no other videos, the whole folder goes to the Recycle Bin.

You can change the audio and subtitle tracks in the details panel. Reel remembers your choice for every file with the same track layout, and for that show. A change you make in mpv while a file plays is remembered the same way.

## Play on TV

Right-click a card or an episode → **Play on TV** lists the TVs (DLNA / UPnP media renderers) on your network. Pick one and the video plays there, with the subtitles Reel would choose (when the subtitles go to the TV, you pick a non-default audio track with the TV remote; the bar says which). A bar at the bottom shows what the TV is doing, with back 10 s, pause, forward 30 s and Stop. Reel resumes where you left off, marks the video watched near the end, and keeps the PC awake while the TV plays from it. The first time, the TV may ask whether to allow this computer: choose Allow.

It uses [go2tv](https://github.com/alexballas/go2tv), a free app. Download the Windows build from https://github.com/alexballas/go2tv/releases/latest, unzip it, and put `go2tv.exe` in `%LOCALAPPDATA%\Programs\go2tv` (Reel finds it there straight away), or in `Program Files\go2tv`, next to `Reel.exe`, or in a folder on `PATH` (then restart Reel).

If a TV isn't found (some VPNs, such as Cloudflare WARP, block discovery), add its IP address in Settings → TVs. go2tv's output for the last cast is in `%LOCALAPPDATA%\Reel\cast\go2tv.log`.

## Where data lives

`%LOCALAPPDATA%\Reel\` holds:

- `settings.json`: folders, autoplay, player path and TV addresses
- `state.json`: watched and played state, and track rules
- `library-cache.json`: ffprobe results and Cinemeta metadata
- `thumbs\` and `art\`: video frames, backdrops, logos and episode stills
- `watch_later\`: mpv's resume points
- `error.log`: anything that went wrong, if something did

To start over, delete the folder. Two environment variables help with testing: `REEL_DATA` uses a different data folder, and `REEL_DIRS` (folders separated by `;`) scans only those folders for this run without saving them.

The player is controlled over the named pipe `\\.\pipe\reel-mpv`. One mpv window is reused for every file.

## Building

### With Docker (any OS, how the release zips are made)

From the repo root:

```sh
docker build -t reel-build docker/        # once
windows/build.sh                          # → dist/Reel-windows-x64.zip and dist/Reel-windows-arm64.zip
```

`build.sh` runs this command once for each architecture, then zips the output:

```sh
docker run --rm -v "$PWD:/src" -v reel-nuget:/root/.nuget reel-build \
  dotnet publish windows/Reel.Windows -c Release -r win-x64 --self-contained -p:EnableWindowsTargeting=true
```

WPF compiles on Linux because the project sets `EnableWindowsTargeting=true`. The output only runs on Windows.

### On Windows

You need the .NET 10 SDK (`winget install Microsoft.DotNet.SDK.10`) or Visual Studio 2026 with the ".NET desktop development" workload.

```powershell
dotnet run --project windows\Reel.Windows                                         # debug run
dotnet publish windows\Reel.Windows -c Release -r win-x64 --self-contained -o out\Reel
```

In Visual Studio, open `windows\Reel.Windows\Reel.Windows.csproj` (it references `core\Reel.Core`) and press F5.

## Code map

- `App.xaml(.cs)`: startup, the theme, and error logging to `error.log`.
- `Theme.xaml`: the palette and dark templates for buttons, text boxes, combo boxes, scroll bars, sliders, menus and tooltips.
- `MainWindow.xaml(.cs)`: the top bar, Home (hero and rows), the grids, search, keyboard navigation, the details and confirm overlays, the toast and Now Playing.
- `Views/`: `CardView`, `StripRow` (a horizontal row), `HeroView`, `DetailView` (with `EpisodeRow`), `NowPlayingBar`, `CastingBar` (Play on TV), `TrackCombo` and `SmoothScrollViewer`.
- `Menus.cs`: the right-click menus, including Play on TV.
- `Images.cs`: decodes images off the UI thread, frozen and cached, picking the backdrop, video frame, still or logo for each place.
- `Native.cs`: the dark title bar and Mica (DWM), and bringing the window forward when the player closes.
- `SettingsWindow.cs`: folders, TVs, autoplay, remembered track patterns, and the player path.

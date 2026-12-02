# Build (and, for Linux, run) Reel's Windows and Linux apps on any machine with Docker.
#   docker build -t reel-build docker/
#   docker run --rm -v "$PWD:/src" reel-build ./docker/build.sh
FROM mcr.microsoft.com/dotnet/sdk:10.0

# GTK4 + libadwaita to build/run the Linux app; mpv/ffmpeg for playback and thumbnails;
# Xvfb + ImageMagick to run it headless and take screenshots.
RUN apt-get update && apt-get install -y --no-install-recommends \
      libgtk-4-1 libadwaita-1-0 gir1.2-adw-1 gir1.2-gtk-4.0 \
      mpv ffmpeg xvfb xauth imagemagick fonts-cantarell fonts-noto-core fonts-noto-cjk \
      adwaita-icon-theme-full dbus-x11 zip file \
    && rm -rf /var/lib/apt/lists/*
ENV DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
WORKDIR /src

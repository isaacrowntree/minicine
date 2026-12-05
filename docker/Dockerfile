# Build (and, for Linux, run) Minicine's Windows and Linux apps on any machine with Docker.
#   docker build -t minicine-build docker/
#   docker run --rm -v "$PWD:/src" minicine-build ./docker/build.sh
FROM mcr.microsoft.com/dotnet/sdk:10.0

# GTK4 + libadwaita to build/run the Linux app; mpv/ffmpeg for playback and thumbnails;
# python3 + mkvtoolnix for the integration suite (tests/integration) and Japanese audio on TVs;
# WebKitGTK 6 for trailers in the Linux app (optional at run time);
# Xvfb + ImageMagick to run it headless and take screenshots; xdotool/socat/jq to drive the UI and mpv IPC in tests.
RUN apt-get update && apt-get install -y --no-install-recommends \
      libgtk-4-1 libadwaita-1-0 gir1.2-adw-1 gir1.2-gtk-4.0 libwebkitgtk-6.0-4 gir1.2-webkit-6.0 \
      mpv ffmpeg xvfb xauth imagemagick fonts-cantarell fonts-noto-core fonts-noto-cjk \
      adwaita-icon-theme-full librsvg2-common dbus-x11 zip file xdotool socat jq \
      python3 mkvtoolnix unzip libgl1 libxcursor1 libxrandr2 libxinerama1 libxi6 libxxf86vm1 \
    && rm -rf /var/lib/apt/lists/*
# go2tv for Play on TV (the integration suite casts to tests/fake-tv). Its GUI libraries load even in CLI mode.
ARG GO2TV=v2.9.0
RUN arch=$(dpkg --print-architecture) && curl -fsSL -o /tmp/g.zip \
      "https://github.com/alexballas/go2tv/releases/download/${GO2TV}/go2tv_${GO2TV}_linux_${arch}.zip" \
    && unzip -o /tmp/g.zip -d /tmp/g && install -m755 $(find /tmp/g -type f -name go2tv | head -1) /usr/local/bin/go2tv \
    && rm -rf /tmp/g /tmp/g.zip
ENV DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1
WORKDIR /src

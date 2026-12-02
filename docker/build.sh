#!/bin/sh
# Builds the Windows and Linux apps into dist/. Runs inside the reel-build image:
#   docker build -t reel-build docker/
#   docker run --rm -v "$PWD:/src" -v reel-nuget:/root/.nuget reel-build ./docker/build.sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p dist
for arch in x64 arm64; do
  # Windows: self-contained folder, zipped.
  w=/tmp/reel-win-$arch/Reel; rm -rf /tmp/reel-win-$arch
  dotnet publish windows/Reel.Windows -c Release -r win-$arch --self-contained -p:EnableWindowsTargeting=true -o $w -v q -nologo
  rm -f dist/Reel-windows-$arch.zip; (cd /tmp/reel-win-$arch && zip -qr9 /src/dist/Reel-windows-$arch.zip Reel)

  # Linux: self-contained folder with a desktop entry and icon, tarred.
  l=/tmp/reel-linux-$arch/reel; rm -rf /tmp/reel-linux-$arch
  dotnet publish linux/Reel.Linux -c Release -r linux-$arch --self-contained -o $l -v q -nologo
  cp linux/com.isaacrowntree.Reel.desktop linux/reel.png linux/README.md $l/
  tar -C /tmp/reel-linux-$arch -czf dist/Reel-linux-$arch.tar.gz reel
done
ls -la dist

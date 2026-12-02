#!/bin/sh
# Builds Reel for Windows (x64 + arm64, self-contained) inside the reel-build Docker image and zips it into dist/.
#   docker build -t reel-build docker/      # once
#   windows/build.sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p dist
docker run --rm -v "$PWD:/src" -v reel-nuget:/root/.nuget reel-build sh -c '
  set -eu
  for arch in x64 arm64; do
    out=/tmp/reel-$arch/Reel
    rm -rf /tmp/reel-$arch
    dotnet publish windows/Reel.Windows -c Release -r win-$arch --self-contained -p:EnableWindowsTargeting=true -o $out
    rm -f dist/Reel-windows-$arch.zip
    (cd /tmp/reel-$arch && zip -qr9 /src/dist/Reel-windows-$arch.zip Reel)
    echo "dist/Reel-windows-$arch.zip: $(du -h /src/dist/Reel-windows-$arch.zip | cut -f1)"
  done'

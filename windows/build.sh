#!/bin/sh
# Builds Minicine for Windows (x64 + arm64, self-contained) inside the minicine-build Docker image and zips it into dist/.
#   docker build -t minicine-build docker/      # once
#   windows/build.sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p dist
docker run --rm -v "$PWD:/src" -v minicine-nuget:/root/.nuget minicine-build sh -c '
  set -eu
  for arch in x64 arm64; do
    out=/tmp/minicine-$arch/Minicine
    rm -rf /tmp/minicine-$arch
    dotnet publish windows/Minicine.Windows -c Release -r win-$arch --self-contained -p:EnableWindowsTargeting=true -o $out
    rm -f dist/Minicine-windows-$arch.zip
    (cd /tmp/minicine-$arch && zip -qr9 /src/dist/Minicine-windows-$arch.zip Minicine)
    echo "dist/Minicine-windows-$arch.zip: $(du -h /src/dist/Minicine-windows-$arch.zip | cut -f1)"
  done'

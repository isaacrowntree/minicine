#!/bin/sh
# Builds the Windows and Linux apps into dist/. Runs inside the minicine-build image:
#   docker build -t minicine-build docker/
#   docker run --rm -v "$PWD:/src" -v minicine-nuget:/root/.nuget minicine-build ./docker/build.sh
set -eu
cd "$(dirname "$0")/.."
mkdir -p dist
for arch in x64 arm64; do
  # Windows: self-contained folder, zipped.
  w=/tmp/minicine-win-$arch/Minicine; rm -rf /tmp/minicine-win-$arch
  dotnet publish windows/Minicine.Windows -c Release -r win-$arch --self-contained -p:EnableWindowsTargeting=true -o $w -v q -nologo
  # The minicine command: a console program beside Minicine.exe, named .com so typing `minicine` finds it before Minicine.exe.
  c=/tmp/minicine-cli-$arch; rm -rf $c
  dotnet publish core/Minicine.Cli -c Release -r win-$arch --self-contained -o $c -v q -nologo
  cp -n $c/* $w/ 2>/dev/null || true
  cp $c/minicine-cli.dll $c/minicine-cli.deps.json $c/minicine-cli.runtimeconfig.json $w/ && cp $c/minicine-cli.exe $w/minicine.com && rm -f $w/minicine-cli.exe
  rm -f dist/Minicine-windows-$arch.zip; (cd /tmp/minicine-win-$arch && zip -qr9 /src/dist/Minicine-windows-$arch.zip Minicine)

  # Linux: self-contained folder with a desktop entry and icon, tarred.
  l=/tmp/minicine-linux-$arch/minicine; rm -rf /tmp/minicine-linux-$arch
  dotnet publish linux/Minicine.Linux -c Release -r linux-$arch --self-contained -o $l -v q -nologo
  cp linux/com.isaacrowntree.Minicine.desktop linux/minicine.png linux/README.md $l/
  tar -C /tmp/minicine-linux-$arch -czf dist/Minicine-linux-$arch.tar.gz minicine
done
ls -la dist

#!/usr/bin/env bash
# Parity tests: every Minicine (macOS app and the shared core used by Windows/Linux) must pick the same
# audio/subtitle tracks for the same files, and those picks must match tests/expected-picks.txt; and they must read
# file names the same way (tests/names.txt; the Kotlin core checks it in `./gradlew :core:test`).
# Also runs the core's unit tests. Needs Docker (or a local .NET 10 SDK) and ffmpeg.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
./tests/make-fixtures.sh "$ROOT/tests/.fixtures" >/dev/null
fail=0
if python3 tools/gen-api.py --check; then echo "PASS  generated API code matches api/openapi.json"; else echo "FAIL  generated API code is out of date"; fail=1; fi
check() {   # name, normalized output file
  if diff -u tests/expected-picks.txt "$2" > "$2.diff"; then echo "PASS  $1 track picks"; else echo "FAIL  $1 track picks"; cat "$2.diff"; fail=1; fi
}
if command -v dotnet >/dev/null && dotnet --list-sdks | grep -q '^10\.'; then
  RUN() { (cd "$ROOT" && "$@"); }
else
  docker image inspect minicine-build >/dev/null 2>&1 || docker build -q -t minicine-build docker/ >/dev/null
  RUN() { docker run --rm -v "$ROOT:/src" -v minicine-nuget:/root/.nuget -w /src minicine-build "$@"; }
  FIX=/src/tests/.fixtures
fi
FIX=${FIX:-$ROOT/tests/.fixtures}

RUN dotnet run --project core/Minicine.Cli -c Release -v q -- --dump-tracks "$FIX" | awk -f tests/normalize.awk | sort > tests/.core-picks.txt
check "core (Windows/Linux)" tests/.core-picks.txt
if RUN dotnet run --project core/Minicine.Cli -c Release -v q -- --check-names tests/names.txt > tests/.core-names.txt; then echo "PASS  core (Windows/Linux) file names"; else echo "FAIL  core (Windows/Linux) file names"; cat tests/.core-names.txt; fail=1; fi
if RUN dotnet test core/Minicine.Tests -c Release -v q --nologo 2>&1 | tail -3 | grep -q "Passed!"; then echo "PASS  core unit tests"; else echo "FAIL  core unit tests"; RUN dotnet test core/Minicine.Tests -c Release --nologo | tail -30; fail=1; fi

if [[ $(uname) == Darwin ]] && command -v swift >/dev/null; then
  (cd macos && swift build -c release >/dev/null)
  macos/.build/release/Minicine --dump-tracks "$ROOT/tests/.fixtures" | awk -f tests/normalize.awk | sort > tests/.mac-picks.txt
  check "macOS" tests/.mac-picks.txt
  if macos/.build/release/Minicine --check-names tests/names.txt > tests/.mac-names.txt; then echo "PASS  macOS file names"; else echo "FAIL  macOS file names"; cat tests/.mac-names.txt; fail=1; fi
else
  echo "SKIP  macOS (needs a Mac)"
fi
exit $fail

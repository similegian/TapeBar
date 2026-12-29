#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
if [[ "$(uname -s)" != Darwin ]]; then echo "Build on a Mac running macOS 14.2 or later." >&2; exit 1; fi
if ! xcrun --find swift >/dev/null 2>&1; then echo "Install Apple's Command Line Tools: xcode-select --install" >&2; exit 1; fi
# spoon.json is the only place where the version is set.
version=$(plutil -extract version raw -expect string TapeBar.spoon2/spoon.json)
source=$(./scripts/source-id.sh)
# Both are in the file name, so that a change always links again.
plist="$ROOT/.build/Info-$version-$source.plist"
mkdir -p "$ROOT/.build"
cp Resources/Info.plist "$plist"
plutil -insert CFBundleShortVersionString -string "$version" "$plist"
plutil -insert TapeBarSourceID -string "$source" "$plist"
# Embed usage descriptions in the executable too; it is launched as a child task.
flags=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$plist")
swift build -c release "${flags[@]}"
bin=$(swift build -c release --show-bin-path)
app="$ROOT/TapeBar.spoon2/TapeBarHelper.app"
mkdir -p "$app/Contents/MacOS"
cp "$bin/TapeBar" "$app/Contents/MacOS/TapeBar"
cp "$plist" "$app/Contents/Info.plist"
codesign --force --sign - --identifier local.tapebar.capture "$app"
codesign --verify --strict "$app"
actual=$("$app/Contents/MacOS/TapeBar" --version)
if [[ "$actual" != "TapeBar helper $version" ]]; then
  echo "Helper version does not match spoon.json: $actual (expected $version)" >&2
  exit 1
fi
echo "$actual"
echo "Built $app"

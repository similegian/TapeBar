#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
if [[ "$(uname -s)" != Darwin ]]; then echo "Build on a Mac running macOS 14.2 or later." >&2; exit 1; fi
if ! xcrun --find swift >/dev/null 2>&1; then echo "Install Apple's Command Line Tools: xcode-select --install" >&2; exit 1; fi
# Embed usage descriptions in the executable too; it is launched as a child task.
flags=(-Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$ROOT/Resources/Info.plist")
swift build -c release "${flags[@]}"
bin=$(swift build -c release --show-bin-path)
app="$ROOT/TapeBar.spoon2/TapeBarHelper.app"
mkdir -p "$app/Contents/MacOS"
cp "$bin/TapeBar" "$app/Contents/MacOS/TapeBar"
cp "$ROOT/Resources/Info.plist" "$app/Contents/Info.plist"
codesign --force --sign - --identifier local.tapebar.capture "$app"
codesign --verify --strict "$app"
actual=$("$app/Contents/MacOS/TapeBar" --version)
expected=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$app/Contents/Info.plist")
if [[ "$actual" != "TapeBar helper $expected" ]]; then
  echo "Helper version does not match bundle metadata: $actual (expected $expected)" >&2
  exit 1
fi
echo "$actual"
echo "Built $app"

#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
helper="$PWD/TapeBar.spoon2/TapeBarHelper.app/Contents/MacOS/TapeBar"
if [[ ! -x "$helper" ]]; then echo "Run ./scripts/build.sh first." >&2; exit 1; fi
# Never touch the user's configured recording directory.
dir=$(mktemp -d "${TMPDIR:-/tmp}/tapebar-test.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
echo "Writing synthetic PCM checkpoints (no microphone or system audio)..."
status=0
"$helper" --test-recovery-interrupt "$dir" || status=$?
if [[ "$status" != 86 ]]; then
  echo "Expected simulated crash exit 86, got $status." >&2
  exit 1
fi
echo "Recovering after simulated crash..."
"$helper" --test-recovery-verify "$dir"

echo "Checking that --version is only a command on its own..."
# Without a directory the helper reports an error and exits 1. No capture.
status=0
output=$("$helper" --template --version) || status=$?
if [[ "$status" != 1 || "$output" != *'"event":"error"'* ]]; then
  echo "A filename template of --version was treated as a command: $output" >&2
  exit 1
fi

echo "Checking that a closed Hammerspoon pipe does not kill the helper..."
# An invalid option makes the helper write one event and exit 1. No capture.
{ sleep 0.3; status=0; "$helper" --source invalid || status=$?; echo "$status" > "$dir/pipe-status"; } | true
status=$(cat "$dir/pipe-status")
if [[ "$status" != 1 ]]; then
  echo "Helper was killed by a closed pipe (status $status)." >&2
  exit 1
fi
echo "PASS: closed pipe."

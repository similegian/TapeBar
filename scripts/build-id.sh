#!/bin/bash
# Print an ID for the committed files that decide how the helper is built and
# tested on a Mac. The same contents give the same ID in any commit.
set -euo pipefail
cd "$(dirname "$0")/.."
git ls-tree -r "${1:-HEAD}" -- .github/workflows/ci.yml Package.swift Resources Sources \
  Tests/RecorderCoreTests TapeBar.spoon2/spoon.json \
  scripts/build-id.sh scripts/build.sh scripts/source-id.sh scripts/test-recovery.sh | git hash-object --stdin

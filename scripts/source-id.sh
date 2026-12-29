#!/bin/bash
# Print an ID for the files that decide what is in the helper, as they are on
# disk now. build.sh stores it in the helper; check-helper.cjs compares it.
set -euo pipefail
cd "$(dirname "$0")/.."
git ls-files --cached --others --exclude-standard -- Package.swift Resources Sources \
  TapeBar.spoon2/spoon.json scripts/build.sh | LC_ALL=C sort -u | while IFS= read -r file; do
  if [[ -f "$file" ]]; then echo "$(git hash-object -- "$file") $file"; fi
done | git hash-object --stdin

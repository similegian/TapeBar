#!/bin/bash
# Replace the helper in the Spoon with the one GitHub Actions built for this commit.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=similegian/TapeBar
if ! command -v gh >/dev/null; then echo "Install the GitHub CLI and run: gh auth login" >&2; exit 1; fi
if [[ -n "$(git status --porcelain -- Sources Resources Package.swift scripts/build.sh TapeBar.spoon2/spoon.json)" ]]; then
  echo "Commit and push your source changes first, so that GitHub builds them." >&2
  exit 1
fi
commit=$(git rev-parse HEAD)
run=$(gh run list --repo "$repo" --workflow ci.yml --commit "$commit" --limit 1 --json databaseId --jq '.[0].databaseId // empty')
if [[ -z "$run" ]]; then
  echo "No GitHub build for $commit. Push it and open a pull request." >&2
  exit 1
fi

dir=$(mktemp -d "${TMPDIR:-/tmp}/tapebar-helper.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
if ! gh run download "$run" --repo "$repo" --name TapeBarHelper --dir "$dir"; then
  echo "The build is not ready, or it failed. See: gh run view $run --repo $repo" >&2
  exit 1
fi
tar -xzf "$dir/TapeBarHelper.tar.gz" -C "$dir"
new="$dir/TapeBarHelper.app"

# Check where it came from before running it.
gh attestation verify "$new/Contents/MacOS/TapeBar" --repo "$repo" \
  --signer-workflow "$repo/.github/workflows/ci.yml" --deny-self-hosted-runners
codesign --verify --strict "$new"
expected="TapeBar helper $(plutil -extract version raw -expect string TapeBar.spoon2/spoon.json)"
actual=$("$new/Contents/MacOS/TapeBar" --version)
if [[ "$actual" != "$expected" ]]; then
  echo "Helper version does not match spoon.json: $actual (expected $expected)" >&2
  exit 1
fi

# The same three files are always replaced, so nothing needs deleting first.
app=TapeBar.spoon2/TapeBarHelper.app
ditto "$new" "$app"
codesign --verify --strict "$app"
echo "Installed $actual from GitHub run $run. Test it, then commit $app."

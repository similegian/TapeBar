#!/bin/bash
# Replace the helper in the Spoon with the one GitHub Actions built from the same source.
set -euo pipefail
cd "$(dirname "$0")/.."
repo=similegian/TapeBar
if ! command -v gh >/dev/null; then echo "Install the GitHub CLI and run: gh auth login" >&2; exit 1; fi
if [[ -n "$(git status --porcelain -- .github/workflows/ci.yml Sources Resources Package.swift Tests/RecorderCoreTests scripts TapeBar.spoon2/spoon.json)" ]]; then
  echo "Commit and push your source changes first, so that GitHub builds them." >&2
  exit 1
fi
# The newest build of the same contents, which can be from an earlier commit.
name="TapeBarHelper-$(./scripts/build-id.sh)"
run=$(gh api "repos/$repo/actions/artifacts?name=$name" \
  --jq '[.artifacts[] | select((.expired | not) and .workflow_run.head_repository_id == .workflow_run.repository_id)] | max_by(.created_at) | .workflow_run.id // empty')
if [[ -z "$run" ]]; then
  echo "GitHub has no finished build of this source. Push it, open a pull request and wait for the mac job." >&2
  echo "If main has changed the source since, merge main into your branch first." >&2
  exit 1
fi

dir=$(mktemp -d "${TMPDIR:-/tmp}/tapebar-helper.XXXXXXXX")
trap 'rm -rf -- "$dir"' EXIT
if ! gh run download "$run" --repo "$repo" --name "$name" --dir "$dir"; then
  echo "Could not download the helper. See: gh run view $run --repo $repo" >&2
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
if [[ "$(plutil -extract TapeBarSourceID raw -expect string "$new/Contents/Info.plist")" != "$(./scripts/source-id.sh)" ]]; then
  echo "The helper was built from different source files." >&2
  exit 1
fi

# The same three files are always replaced, so nothing needs deleting first.
app=TapeBar.spoon2/TapeBarHelper.app
ditto "$new" "$app"
codesign --verify --strict "$app"
echo "Installed $actual from GitHub run $run. Test it, then commit $app."

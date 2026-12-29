# Development

[Back to TapeBar](../README.md)

## Build the helper

You need Apple's Command Line Tools (`xcode-select --install`) with Swift 6 or later.

```sh
git clone https://github.com/similegian/TapeBar.git
cd TapeBar
./scripts/build.sh
```

This compiles the helper, signs it ad hoc and places it in `TapeBar.spoon2`. To run your copy, add `path` to your Hammerspoon config. It takes precedence over `source` until you remove it:

```js
hs.spoons.use("TapeBar", {
  source: "similegian/TapeBar",
  path: "~/TapeBar/TapeBar.spoon2", // your working copy
  start: true
})
```

Reload the config after each change, and do not rebuild while recording.

## Release

The helper is committed, because Hammerspoon installs the Spoon exactly as it is in the repository. For a release, change the version in `TapeBar.spoon2/spoon.json` on a branch, and update the changelog and the version at the top of the README. The menu and the helper take their version from `spoon.json`. Then choose where the helper comes from:

- **Built on your Mac:** run `./scripts/build.sh`, test the helper, and commit it together with its source.
- **Built by GitHub:** commit the source, push and open a pull request. When CI has built the helper, run `./scripts/fetch-helper.sh`, test the helper, commit it and push. The script needs the [GitHub CLI](https://cli.github.com). It verifies that this repository's workflow built the helper. Until you commit the new helper, the `quick` job fails, because the old one was built from different source.

CI accepts either. Only a helper built by GitHub has a public record of where it was built.

After merging, tag the merge commit on `main` with the version. `-s` signs the tag, which needs a signing key in Git:

```sh
git switch main && git pull --ff-only
git tag -s v0.7.5 -m "TapeBar 0.7.5"
git push origin v0.7.5
```

Hammerspoon only offers an update when the version in `spoon.json` changes. Tags do not affect updates.

GitHub signs a record of each helper it builds. Anyone can check a committed helper that came from GitHub:

```sh
gh attestation verify TapeBar.spoon2/TapeBarHelper.app/Contents/MacOS/TapeBar --repo similegian/TapeBar
```

This shows which source and workflow produced the file. It is not Apple notarization: the helper is still signed ad hoc. Version 0.7.2 and earlier were built on the developer's Mac and have no such record.

## Automated tests

```sh
node --check TapeBar.spoon2/init.js
node Tests/hammerspoon-mock.test.cjs   # menu controller, against a mock Hammerspoon
swift test                             # timing, mixing, naming and recovery logic
./scripts/build.sh
./scripts/test-recovery.sh             # crash recovery and export, needs a build
```

`swift test` uses Swift Testing and works with the Command Line Tools alone (Swift 6 or later). Node is only needed for the controller tests.

GitHub Actions runs these on pull requests:

- **`quick`**, on Linux: the controller tests, and a check that the committed helper has the version in `spoon.json` and was built from the current source. The build stores an ID of the source files (`scripts/source-id.sh`) in the helper.
- **`mac`**: the unit tests, the helper build and the recovery test. Mac runners are scarce, so this job is skipped when the files it depends on (listed in `scripts/build-id.sh`) are the same as on `main`, or when a helper that GitHub built from the same files can still be downloaded. If a build fails only because no runner was available, choose **Re-run failed jobs**.

Nothing runs again after a merge. To test `main` itself, start the CI workflow by hand from the Actions tab.

The recovery test needs no permissions and records no real audio. In a temporary folder it writes 67 seconds of synthetic PCM, simulates a hard process exit after six checkpoints, and recovers the first 60 seconds. It checks that an interruption just after saving does not lead to a second copy, that audio arriving too late is reported, the exact duration, the checkpoint seam, filename collisions, that a live recording cannot be recovered or discarded, and that the unsealed tail is kept. It also exports WAV and M4A, covers headset sample rates and a device switch during recording, and checks that the helper survives a closed Hammerspoon pipe.

## Manual checks

Automated tests cannot reproduce real devices. After changing capture code, use disposable recordings to check:

- **Every source:** system, application, microphone and both mixed modes. In application mode, confirm that other apps are excluded.
- **Headset switch:** connect and disconnect a Bluetooth headset during a mixed and a microphone-only recording. Expect one message per switch and at most a second or two without your voice. macOS pauses media players when a headset disconnects.
- **Selected microphone:** choose a specific device and disconnect it while recording. Expect an error and a saved file, not a different microphone.
- **Quit:** quit Hammerspoon while recording. The finished file should appear in the output folder.
- **Crash:** force-quit TapeBar (not Hammerspoon) in Activity Monitor after 40 seconds, then recover the recording. Repeat and move it to the Trash.
- **Long recording:** record system audio and the microphone for ten minutes, with speech playing through the speakers at the start and end. A growing echo means the inputs drift.
- **Permissions:** deny microphone or system audio access and confirm that TapeBar says so.
- **Low disk space:** use a small disposable volume, never your startup disk.

## Architecture

The Hammerspoon JS controller owns the UI and settings. The headless Swift helper uses Apple's process taps, and an input-only AUHAL unit for the microphone. With System default, that unit is reopened when the macOS default input changes; AVAudioEngine is avoided because it couples the default input and output, which fails while a Bluetooth headset connects. The unit uses the device's UID and checks its local current-device property rather than modifying global input preferences. Each source supplies host timestamps where available; the mixed source places speaker and mic blocks on a common 48 kHz stereo timeline on a dedicated queue before passing them to the writer. The serial recording worker writes short PCM WAV segments through `RecordingJournal`; sealing releases AVAudioFile, synchronizes the file and publishes a committed segment filename. A private journal directory contains metadata and a process-held advisory lock. A separate serial finalizer reads each segment in bounded buffers, writes WAV or AAC, verifies the resulting duration, synchronizes it and moves it into the output directory without replacing an existing file. Just before the move it records the file's name and identity in the journal, so that recovery after an interruption at this point finds the saved file. Only then are original segments removed. If interrupted before commit, the unlocked journal remains discoverable in the selected output directory. Disk-space checks reserve space conservatively for export. No shell interpolation is used.

`RecorderCore` includes the sound trigger, signal diagnostics, filename templating and a deterministic timeline mixer, with Swift Testing cases. `BlockPlacer` joins each input's blocks seamlessly and follows clock drift with an inaudible stretch. Application capture uses the undocumented `responsibility_get_pid_responsible_for_pid` when available, and falls back to bundle identifiers only when no other running application could match. The build script signs the local helper ad-hoc; it is not a notarized distribution.

MIT licence — see [LICENSE](../LICENSE).

References: [Apple Core Audio taps](https://developer.apple.com/documentation/CoreAudio/capturing-system-audio-with-core-audio-taps), [AVAudioTime](https://developer.apple.com/documentation/avfaudio/avaudiotime), [Hammerspoon 2 Spoons](https://www.hammerspoon.org/2/latest/js/spoons-guide.html).

## Artwork

The original geometric project logo and matching monochrome menu-bar stencil are in `assets/` and `TapeBar.spoon2/assets/`. Regenerate both with `python3 scripts/generate-icons.py` (requires Pillow only for design-time regeneration; not for build or runtime).

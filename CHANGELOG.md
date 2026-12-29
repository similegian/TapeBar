# Changelog

## 0.7.5

- When you record playback and a microphone, TapeBar now says if part of either arrives too late to be included, during the recording and again when it is saved. Before, short pieces could go missing without a message.
- If TapeBar is interrupted just after saving a recording, recovering it no longer creates a second copy.
- If the application you are recording quits, TapeBar says that its audio is no longer recorded. If it is unclear whether audio comes from the selected copy of an application, it is left out, also when that changes during the recording.

## 0.7.4

- Recordings no longer start with a short, loud burst of noise when a Bluetooth headset microphone switches on. TapeBar silences the first 0.1 seconds after the headset starts to deliver sound. A headset microphone that is already in use, for example in a call, is not affected.

## 0.7.3

- **Channels** says when the playback and microphone levels add up to more than 100%, because loud sound may then clip.
- A recording that cannot save its details at the start, for example on a full disk, no longer leaves an empty folder that appears as an unreadable recovery. The error is still shown.

## 0.7.2

- You can start recording an application before it plays anything, for example before a call connects. TapeBar records your microphone meanwhile, and the application joins when it starts to play. Before, the recording did not start.

## 0.7.1

- Recovered recordings remember whether the two sides are on separate channels, so `onSaved` can still label who is speaking after an interruption.
- The transcription example no longer replaces an existing transcript, and reports a transcript that could not be saved.

## 0.7.0

- New `onSaved` setting: a function in your Hammerspoon config that TapeBar calls with each saved or recovered recording. The recording guide has an example that transcribes calls locally.

## 0.6.0

- New **Channels** menu for recordings of playback and a microphone. Choose **Mic left, playback right** to keep the two sides of a call apart in one file, for editing or transcription. **Mixed** is still the default. The playback and microphone levels moved here from **Mix levels**.

## 0.5.4

- While a scheduled recording waits, TapeBar keeps track of the selected application, so another copy opened in the meantime is not recorded if the selected one quits.
- If M4A encoding fails, TapeBar checks for free space before saving a WAV instead of filling the disk. The checkpoints are kept, and the message says how much space to free.
- Pausing a mixed recording can no longer include the first instant of the pause when the device drops audio. Recording pauses 0.02 seconds before you click.

## 0.5.3

- If the copy of an application you selected quits, TapeBar no longer records another copy that was already running, whether you start by hand or on a schedule. A scheduled recording that cannot start says why in the menu.
- Pausing while an audio device has stopped delivering now saves the latest audio to a checkpoint within a few seconds, instead of leaving it at risk in a crash.
- Resuming a mixed recording can no longer include the last instant of the pause. Recording resumes 0.02 seconds after you click.
- M4A recordings need about half as much free disk space: 3 GB instead of 6 GB for two hours. TapeBar now keeps room for the M4A rather than a full WAV. If encoding fails and a WAV does not fit, the checkpoints are kept for recovery.

## 0.5.2

- Fixed pausing a mixed recording: the last half second before a pause was lost, and about half a second captured before resuming was recorded. Pauses now follow the time audio was captured, for every source.
- With several copies of an application running, the one you select is recorded. If that is ambiguous, TapeBar asks instead of guessing.
- A helper crash while finishing is reported as an error that points to recovery, instead of "Saved" or "No audio was saved".
- Interrupted recordings with damaged details are no longer described as having no checkpoints. The menu says that the folder may contain playable audio.
- Corrected the free space needed for a two-hour recording: 6 GB for both formats.
- A filename template of `--version` no longer prevents recording.

## 0.5.1

- M4A is the default format, at 96 kbps. The bitrate menu says what each setting is for.
- The capture helper is included, so TapeBar installs with one line and no build step.
- Checkpoints are saved about every 10 seconds instead of 30, so a crash loses less audio.
- The system-default microphone is followed when it changes during a recording, for example when a headset connects. If it cannot be restarted, the recording stops and is saved. Previously a mixed recording could continue without your voice and without a warning.
- System and application audio capture reconnects when the output device changes.
- A recording stays in one file when a device switch changes the sample rate, instead of stopping.
- M4A now accepts devices above 48 kHz, such as audio interfaces running at 96 kHz.
- The `{app}` filename variable is now `System audio` or `Microphone` instead of `none` when no app is selected.
- Fixed one-sample gaps, audible as faint clicks, in mixed recordings when device clocks differ slightly.
- Fixed M4A export for 8, 16 and 24 kHz microphones, common with Bluetooth headsets. If M4A encoding still fails, WAV is saved instead.
- If Hammerspoon quits or crashes, the helper now finishes and saves the recording instead of being killed by its closed pipe.
- WAV recordings start a new file before the 4 GB WAV limit, so very long recordings can always be exported.
- A slow disk no longer ends a recording after about one second of delay; the buffer now holds about ten.
- Microphones and interfaces with more than two inputs now work, recording inputs 1 and 2.
- Application mode also matches helper processes by the app responsible for them (needed for Safari), and picks up audio processes started during a recording.
- Interrupted recordings can be moved to the Trash from the recovery menu. The menu shows the last result instead of always "Checking…", and **Check again** reports what it found.
- Playback capture is watched for stalls: TapeBar reconnects it, and tells you if playback is not being recorded.
- A mixed recording continues when both inputs drop out briefly, and keeps the last half second if it has to stop.
- Selecting an application no longer includes a separate app with a similar identifier, such as Chrome Canary with Chrome.
- Output folders without file locking are refused with a clear message.
- Unit tests use Swift Testing and no longer need Xcode. Added continuous integration.

## 0.5.0

- Crash-resistant local recording with independent PCM WAV checkpoints sealed approximately every 30 seconds and on pause/stop.
- Normal WAV/M4A export combines checkpoints into one file; original checkpoints are kept until the output is validated and saved.
- Discover and recover interrupted recordings from the menu, with a WAV recovery option and access to checkpoint folders. Journals are locked while in use; unsealed tails are retained separately after recovery.
- Disk-space reserve, early warning and safe stop, plus visible checkpoint progress.
- Synthetic native crash-recovery integration test; 34 automated Hammerspoon controller mock scenarios. Native Mac testing is still required.

## 0.4.2

- Fixed the idle cassette appearing nearly black on dark menu bars: resize the image before enabling template tint, and fall back to a native tape or waveform symbol if the template cannot be enabled.
- Includes the first-launch settings fix from 0.4.1. All 30 controller mock scenarios passed. No capture-engine changes.

## 0.4.1

- Skip reading the preferences file before it exists, avoiding a normal first-launch missing-file error in the Hammerspoon console. Preferences are still saved on the first change.
- All 29 controller mock scenarios passed. No capture-engine changes.

## 0.4.0 — TapeBar

- Renamed the project, Spoon, native helper and bundle identity to TapeBar.
- New tagline: **Any app. Any microphone. One recording.**
- Redesigned the GitHub README and added separate recording and development guides.
- Added an original cassette logo and matching monochrome idle menu-bar icon; native recording-state symbols remain.
- Fresh TapeBar settings and recording defaults; no import or migration of private-development SoundLatch settings or recordings.
- Retained the existing capture engine, microphone selector, formats, sound trigger, scheduling, mix and naming options.
- All 28 controller mock scenarios passed. New native build and explicit device-selection path still await Mac validation.

## 0.3.1 — development release

- Added connected-microphone selection, persistent device UID, System default, refresh, and active input-device name.
- Added an input-only Core Audio HAL unit for an explicit device without changing the macOS default input. Missing devices fail explicitly; detected route loss or stalled input stops and finalizes the recording.
- Menu header displays only the running controller version, e.g. SoundLatch v0.3.1.
- Kept the validated v0.3.0 default-microphone capture, mixer, application isolation, AAC and filename templates.
- All 26 controller mock scenarios passed. New native device-selection path awaits a live macOS build and hardware validation.

## 0.3.0 — development release

- Added application + microphone and system + microphone, timestamp-aligned 48 kHz stereo mixer, independent gain and input indicators.
- Added compressed bitrate options for AAC.
- Added filename templates, date codes, named tokens, per-session counter, safe collision suffixes and migration of old prefix settings.
- Shortened permission guidance and warning text.
- Preserved other v0.2 functionality. Native Mac compilation succeeded on the user’s Mac, and the user confirmed mixed audio, application isolation while mixing, and the application filename variable. All 20 controller mock scenarios passed.

## 0.2.0 — development release

### Added
- First-run permission guide and permanent system audio permission help.
- Live menu-bar RMS level indicator, detailed menu snapshot, and SF Symbol states.
- Warnings for absent callbacks and near-silent manual recordings; silent recordings remain saved.
- Per-file signal diagnostic metadata from helper.
- Custom filename prefix with safe validation.
- Opt-in global keyboard shortcuts with conflict checks and cleanup.
- Hammerspoon shutdown handling.
- Expanded controller mock tests and additional Swift XCTest cases.

### Retained
- Original system/process tap and microphone capture implementation.
- WAV and M4A encoders, sound activation and silence behavior, scheduling, duration limit, existing preferences and output naming defaults.
- macOS 14.2 minimum; no extra runtime dependencies.

### Limitations
- System audio access may require manual authorization of the Hammerspoon host. The guide is not a grant or a permission preflight.
- A no-signal warning cannot distinguish missing permission from a quiet source.
- Mac compilation and hardware tests for v0.2 subsequently passed, including recording finalized during Hammerspoon restart.
- FLAC, multiple simultaneous sources, and recurring schedules deferred.

## 0.1.0 — first prototype

- Native system/per-app and microphone capture; manual and sound-triggered recording; pause/resume; single scheduled recording; time limit; WAV and M4A; original menu-bar controller.
- User-confirmed real Mac tests passed for capture, app isolation, microphone, sound activation, file formats, scheduling and time limits. System/audio permission had to be granted manually.

# TapeBar

<img src="assets/tapebar-logo.png" alt="TapeBar cassette logo with red recording dot" width="112" align="right">

**Any app. Any microphone. One recording.**

A free, open-source menu-bar audio recorder for macOS, powered by [Hammerspoon 2](https://www.hammerspoon.org/2/). Capture system audio, an individual application, your microphone, or both sides of a call. Record on demand, when sound starts, or at a scheduled time.

No subscriptions. No accounts. No cloud processing. Your recordings stay on your Mac.

**Version 0.7.4** · MIT licence · Hammerspoon 2 · macOS 27 or later

<img src="assets/menu.png" alt="TapeBar menu with recording controls, audio source, microphone, format and recovery options" width="401">

## Features

- **System and application audio:** record everything you hear, or isolate a selected application, without recording unrelated apps.
- **Microphone capture:** use the system-default input or select a connected microphone in TapeBar.
- **Mixed recording:** capture playback and microphone together in one stereo file, with separate level meters and mix gains. Or keep the two sides apart: microphone on the left, playback on the right.
- **Transcripts and other next steps:** run your own function for each saved recording, for example to [transcribe calls on your Mac](#transcribe-calls-on-your-mac).
- **Manual, automatic and scheduled recording:** start or stop at will, pause and resume, trigger on sound, finish or pause a file during silence, schedule a one-time start, and set an optional duration limit.
- **M4A or WAV:** small M4A files with a choice of bitrate, or lossless WAV for editing. Nothing extra to install.
- **Crash recovery:** continuously write local PCM checkpoints, seal about every 10 seconds, and recover interrupted recordings from the menu. Low-space warnings and a conservative automatic stop protect recorded audio.
- **Custom filename templates:** include the date, time, application, source, mode, file counter and more. Preview filenames and avoid collisions.
- **At-a-glance controls:** an idle cassette icon, changing recording-state icons, a live level meter, signal warnings and optional global keyboard shortcuts.
- **Local-only:** no virtual audio driver, telemetry, account, subscription or recording upload.

## Requirements

- [Hammerspoon 2](https://github.com/Hammerspoon/Hammerspoon2/releases/latest), which needs macOS 27 or later. Hammerspoon 1 and Lua are not supported.

## Install

1. Install Hammerspoon 2 and open it once to create your `init.js` file.
2. Open `~/.config/Hammerspoon2/init.js` in a plain-text editor, keep your existing code and add this once:

   ```js
   hs.spoons.use("TapeBar", { source: "similegian/TapeBar", start: true })
   ```

3. Save the file and choose **Reload Config** from the Hammerspoon menu. The first time, TapeBar downloads in the background. A cassette icon then appears in the menu bar. Its menu starts with **TapeBar** and the version number.

**To update**, stop any recording, run `hs.spoons.update("TapeBar")` in the Hammerspoon 2 console and reload the config. macOS may ask for audio permissions again after an update.

TapeBar includes a small capture helper written in Swift, because Hammerspoon cannot record system audio itself. It is ready to use, but signed without an Apple Developer account and not notarized. The full source is in this repository; you can [build it yourself](docs/development.md#build-the-helper) instead.

The default recording directory is `~/Music/TapeBar`; choose a different folder from the menu if you prefer.

> **Permissions:** System or application audio capture requires macOS audio recording permission. In System Settings → Privacy & Security → Screen & System Audio Recording, enable Hammerspoon 2 under System Audio Recording Only (or the equivalent section on your OS). If necessary authorize TapeBar Helper as well. Restart Hammerspoon after changing permissions. Microphone capture requires separate microphone permission. TapeBar does not bypass or automatically grant these permissions.

## Quick start

### Choose what to record

| Source | Audio written to the file |
| --- | --- |
| System audio | All captured system playback |
| Application | Playback from the selected application |
| Microphone | Your selected microphone |
| System audio + microphone | System playback and your microphone, mixed |
| Application + microphone | Selected application playback and your microphone, mixed |

For microphone modes, choose **Microphone → System default** or select a connected device. The selection is remembered without changing your Mac's global microphone preference.

Choose a format, then select **Start recording**. The menu bar displays elapsed recorded time and signal level; select the icon to pause, resume or stop.

### Record a browser call

1. Obtain consent from everyone taking part and use headphones to minimize acoustic echo.
2. Select **Source → Application + microphone → your browser**, then choose the microphone.
3. Start manually to preserve conversational pauses; open the TapeBar menu to verify that both Playback and Mic meters respond.
4. Stop, listen to the test recording, and verify both sides before recording an important call.

A browser is captured as an application, not as one specific tab. Close other audio-playing tabs in that browser. If the browser's audio isn't captured in application mode, try System audio + microphone.

To edit the two sides separately, or to help a transcription tool tell who is speaking, choose **Channels → Mic left, playback right** before you start. It is still one file. See [separate sides](docs/recording-guide.md#separate-sides).

### Transcribe calls on your Mac

TapeBar can hand each finished recording to a function in your Hammerspoon config. The recording guide has a ready-made one that uses [Whisper](https://github.com/ggml-org/whisper.cpp) to write a text file next to the recording, without sending audio anywhere. With the two sides on separate channels, it shows who is speaking:

```text
Me: Hello, can you hear me? I would like to talk about the garden.
Them: Yes, I can hear you. The tomatoes are growing very well this year.
```

It needs a few free tools and a speech model, which are not part of TapeBar. Accuracy depends on the language, the model and the sound quality. Follow the [step-by-step instructions](docs/recording-guide.md#example-transcribe-on-your-mac), or [write your own function](docs/recording-guide.md#do-something-with-each-recording).

### Automatic recording

- Select **Record when sound is detected** to arm the recorder.
- Configure the trigger threshold and quiet time under **Sound detection**.
- Select whether prolonged silence should finish the file or pause the same recording.
- Use **Schedule recording…** for a one-time future start, optionally with a time limit. Keep the Mac awake and Hammerspoon running.

### Choose a format

| Format | Use it for |
| --- | --- |
| M4A (default) | Small files that play almost anywhere. |
| WAV | Lossless audio for editing. About 1 GB per hour. |

For M4A, pick a bitrate under **Format → M4A bitrate**:

| Bitrate | Use it for | Size per hour |
| --- | --- | ---: |
| 64 kbps | Speech, voice notes | 29 MB |
| 96 kbps (default) | Calls, videos, everyday use | 43 MB |
| 128 kbps | Music | 58 MB |
| 192 kbps | High-quality music | 86 MB |

Both formats use local WAV checkpoints during capture, which are combined into one file when recording ends. Wait for the finishing indicator to disappear. If M4A encoding fails, TapeBar saves WAV instead; failed exports keep their original checkpoints.

### Long calls and interrupted recordings

TapeBar writes independently playable WAV checkpoints directly into a private hidden folder in your selected recordings directory. About every 10 seconds of recorded audio (and on pause/stop), it closes and synchronizes the latest checkpoint. Your menu shows the current file's checkpointed time once a checkpoint is sealed.

- On a normal stop, TapeBar creates **one** M4A or WAV file, then removes its checkpoints only after the export is readable and saved. In sound-split mode, each split remains a separate recording.
- After a crash, restart Hammerspoon, open the TapeBar menu and choose **Recover interrupted recording** → the recording → **Recover recording**. Choose **Recover as WAV** if compressed export fails. If you changed output folders, select the original recording folder to find its checkpoints.
- If a crash happens mid-checkpoint, the latest approximately 10 seconds plus queued audio may not be recoverable; a recording interrupted before the first checkpoint may have no sealed audio. TapeBar retains the unsealed tail separately for possible manual repair. Recovery is best effort, not a guarantee against disk failure, corruption or power loss.
- Low disk space triggers a warning and eventually an automatic stop. Leave room for both checkpoint data and the final export. For a two-hour stereo 48 kHz call, reserve at least **6 GB free** if using WAV, **3 GB free** for M4A. With less space TapeBar may stop early. Actual use depends on format, device and other applications. If finalization runs out of space, free some room and retry recovery.
- For important calls, make a short test recording first and wait until TapeBar finishes before quitting Hammerspoon or shutting down your Mac.

### Name your files

Under **Preferences → Filename template…**, enter a naming pattern. The file extension is automatic.

| Template | Example |
| --- | --- |
| `TapeBar_{date}_{time}_{id}` | `TapeBar_2026-12-28_10-20-30_A1B2C3D4.m4a` |
| `Call_{app}_{date}_{time}` | `Call_Brave Browser_2026-12-28_10-20-30.m4a` |
| `Interview_%Y-%m-%d_{counter}` | `Interview_2026-12-28_003.m4a` |

Enable optional shortcuts under Preferences:

| Shortcut | Action |
| --- | --- |
| Control + Option + Command + R | Start / stop |
| Control + Option + Command + P | Pause / resume |

## Use it responsibly

TapeBar is a general-purpose audio recorder. You are responsible for how you use it.

- **Get consent before recording people.** Laws on recording calls and conversations differ between countries, states and territories, and some require everyone's agreement. Tell everyone and get a clear yes before you start. Sharing a recording may need separate permission.
- **Respect copyright.** Record only what you own, have permission to record, or are allowed to record by law. Streaming services may also forbid recording in their terms. TapeBar does not bypass copy protection.
- **Keep recordings safe.** They are saved as ordinary, unencrypted files on your Mac.

This is general information, not legal advice.

## Further reading

- [Recording guide and troubleshooting](docs/recording-guide.md) — microphones, call recording, permissions, compressed file sizes, filename variables and sound detection.
- [Architecture and testing](docs/development.md) — native helper, controller, development commands and Mac verification checklist.
- [Changelog](CHANGELOG.md) — release history.

## Release status

TapeBar is an early release. Version 0.5.4 was tested on a real call in its main use case: a 100-minute Messenger call in Brave, recorded to M4A with Application + microphone and a Bluetooth headset for both listening and speaking, with no problems and both sides in sync. Earlier versions were tested on a real Mac for system, application and default-microphone capture, sound trigger, mixed capture, per-app isolation, permissions and graceful reload.

Automated tests cover the menu controller, timing and mixing, file naming, crash recovery and export in every format. They use synthetic audio. Version 0.5.1 was also tested on a real Mac: switching to and from a Bluetooth headset while recording, Safari in application mode, sound detection, quitting Hammerspoon and a helper crash during a recording, and a ten-minute mixed recording with no measurable drift.

Please test a short recording of every input you intend to use before relying on TapeBar for an important call.

## Licence

Copyright (c) 2026 Simi Legian. TapeBar is available under the [MIT License](LICENSE). It is an independent project; it is not affiliated with Apple or Hammerspoon. Inspired by the functionality of Linux Audio Recorder, with its own implementation and interface.

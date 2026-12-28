# Recording guide

[Back to TapeBar](../README.md)

## Choose a microphone

- Open TapeBar → **Microphone**. Choose **System default** to use the macOS default input (the default for a new installation). Or choose a listed microphone.
- A device is remembered by its Core Audio UID. Names are for display; two similarly named devices are separate choices. The selector applies to Microphone, System audio + microphone and Application + microphone. It is ignored for playback-only modes.
- If you connect a new device, open the menu again after a few seconds or choose **Refresh microphone list**, then reopen the menu. The list is queried asynchronously without opening an audio stream.
- Confirm the active **Input device** line and signal meter during a test recording. Selecting a device does not alter the macOS-wide default input or change the hardware input volume. If signal is too low, adjust the input level in System Settings → Sound → Input before recording. Some devices have fixed gain.
- Device choice cannot be changed during recording or while a schedule is armed. If an explicitly chosen device is disconnected before the recording starts, TapeBar shows an error instead of recording the wrong microphone. During capture, the dedicated input checks the selected route and whether audio buffers continue arriving. On detected loss, the session stops and saves captured audio; the selection stays remembered.
- With **System default**, TapeBar follows the macOS default input if it changes during a recording and tells you once the new microphone is working. Expect a second or two without your voice while the device switches. The recording stays in one file even if the new device uses a different sample rate. If no input delivers audio after several attempts, the recording stops and is saved.
- System and application audio are followed too: when the output device changes, TapeBar reconnects within about a second. macOS pauses most media players when a headset disconnects; press play again to continue. TapeBar keeps recording meanwhile.
- Devices with more than two inputs record inputs 1 and 2.
- Bluetooth headset profile changes can renegotiate sample rate or interrupt the input/output stream. Stop, reconnect, refresh the list and choose the device again if necessary. Try System default if a specific device cannot be opened.
- No extra microphone permission should be necessary for changing devices, but macOS may request permission again if the updated helper is recognized as a different signed application.

Optional device-list diagnostic after building:

```sh
./TapeBar.spoon2/TapeBarHelper.app/Contents/MacOS/TapeBar --list-microphones
```

## Recording a browser call (including Messenger)

1. Inform the other participants and obtain their consent before recording. Test with a consenting person first.
2. Use headphones/headset to avoid the microphone physically picking up the playback audio again. Select your microphone in TapeBar’s **Microphone** menu, and make sure its hardware input level is adequate in System Settings → Sound → Input.
3. From TapeBar choose **Source → Application + microphone → your browser**. You can start recording before the call connects: TapeBar records your microphone, and the browser joins when it first plays audio. This captures browser audio, not a specific tab. Stop other audio in tabs of that browser. If the browser's call audio does not reach this tap, try **System audio + microphone** instead; that captures all system playback.
4. Select **WAV** for the first short two-sided test. Open the menu during the recording and confirm both Playback and Mic meters respond when the other person and you speak. Stop and play back the saved file, verifying both voices and that the timing sounds natural.
5. Choose **M4A** and **Format → M4A bitrate → 96 kbps** (or 64 kbps if the voice quality is sufficient). Use manual Start/Stop for calls, rather than sound activation, to keep conversational pauses.
6. Under **Channels**, adjust the playback and microphone levels independently if one side is too quiet. Defaults are 50% each, providing headroom. Gains above 50% may clip when both sources are loud.
7. Confirm a longer test (several minutes) before a real call. Two separate audio devices can have different clocks and buffering; capture timestamps align blocks and a small reorder buffer handles normal callback jitter. Linear interpolation is used for sample-rate conversion; invalid host timestamps fall back to arrival time. This setup has been used with version 0.5.4 for a real 100-minute Messenger call in Brave, with a Bluetooth headset as both output and system default microphone, and both sides stayed in sync. Other browsers and headsets may behave differently. If the mixer reports an alignment failure, it stops rather than knowingly accumulating a corrupted timeline.

Mixed capture saves both sources into one stereo file, by default with both sides in both ears. It is not a multitrack editor, and does not monitor recorded audio back into the headset. It does not add echo cancellation. If the other side uses a browser helper process not belonging to the expected application bundle, app capture may miss it; use system + microphone as the fallback. If neither input, or one input alone, has ever produced measurable signal, TapeBar shows diagnostic status and may warn on save. Silence alone does not prove a permission problem.

### Separate sides

With **System audio + microphone** or **Application + microphone** selected, **Channels** sets how the two sides share the stereo file:

- **Mixed** (default): both sides in both ears. Best for listening.
- **Mic left, playback right:** your microphone only on the left channel, everything else only on the right. Best for editing, or for transcription tools that read each channel separately. It can be tiring to listen to on headphones.

Each side becomes mono, so stereo music in the playback loses its stereo image. The sides are not added together, so each is recorded at its own level and the level settings under **Channels** do not apply. File size, checkpoints and recovery are the same as for a mixed recording. TapeBar cannot separate a recording that was already saved as mixed.

A headset matters here too: with loudspeakers, the microphone also picks up the other side.

To get two files, open the recording in Audacity and choose **Split Stereo to Mono** from the track menu, or use [ffmpeg](https://ffmpeg.org):

```sh
ffmpeg -i call.m4a -af "pan=mono|c0=c0" me.wav -af "pan=mono|c0=c1" them.wav
```

### Privacy permissions

Enable **System Audio Recording Only** for Hammerspoon 2 in System Settings → Privacy & Security → Screen & System Audio Recording (or the equivalent on your OS). If needed, add TapeBar Helper from inside the installed Spoon. Completely restart Hammerspoon after changing access. Mixed recording additionally needs Microphone permission (macOS should prompt on the first microphone capture). The guide does not bypass or automatically verify permissions. A newly signed helper or different bundle identifier might require reauthorization if permission was granted to the helper rather than the host.

## Format and file size

At a constant bitrate, approximate encoded file size per hour is:

| Bitrate | Size/hour |
| --- | ---: |
| 64 kbps (speech, voice notes) | 28.8 MB |
| 96 kbps (calls, videos, everyday use; default) | 43.2 MB |
| 128 kbps (music) | 57.6 MB |
| 192 kbps (high-quality music) | 86.4 MB |

For calls, 64–96 kbps is a good starting point; listen to a sample before choosing. Low-sample-rate microphones support only lower AAC bitrates (at most 48 kbps at 16 kHz), so recordings from them are stored at 48 kHz. Compressed recordings from devices above 48 kHz are converted to 48 kHz; WAV keeps the higher rate.

All output formats use independently sealed WAV checkpoints while recording. They hold 24-bit PCM. The helper writes one checkpoint about every 10 seconds of captured audio, and also seals the current checkpoint when paused or stopped. A serial export worker combines them into the selected format, so a previous sound-triggered split can finish while recording the next split. If any export fails, it retains the checkpoints for recovery. A WAV file cannot exceed 4 GB, so WAV recordings continue in a new file shortly before that point (about 3 hours 45 minutes of 48 kHz stereo WAV). M4A is encoded directly from checkpoints and has no such limit, although a longer one cannot be recovered as a single WAV. If M4A encoding fails, TapeBar saves WAV instead. Do not forcibly quit while the hourglass icon is visible.

### Recovery after an interruption

When opening TapeBar, unlocked journals in the chosen output directory are scanned automatically. If interrupted recordings exist, use **Recover interrupted recording** and choose the recording and either **Recover recording** or **Recover as WAV**. Recovery does not start capture, and will not overwrite previous files. If you changed the recording directory, select the earlier directory to find old journals.

Checkpoints are stored in hidden `.tapebar-recovery-<UUID>` directories, alongside a manifest and lock. Each `segment-00000001.wav`, etc., is a finalized segment. If no segment was sealed before the interruption, TapeBar offers to open the folder instead. A damaged/unsealed final segment is not promised recoverable; when sealed segments are successfully recovered, the unsealed file is retained separately under a hidden `.tapebar-unsealed-<UUID>.wav` name. Finder's Command+Shift+. toggles hidden-file visibility. **Move to Trash…** discards an interrupted recording you no longer need. If recovery fails, keep the whole journal and retry after freeing disk space, or open the folder to play the individual sealed WAVs. Do not modify a live journal.

A 48 kHz stereo two-hour recording stages about 2.07 GB of 24-bit PCM. Export temporarily uses additional disk space. Leave approximately 6 GB free for WAV and 3 GB for M4A for this example. If M4A encoding fails and there is no room for a WAV instead, the checkpoints are kept: free some space, then recover the recording. TapeBar estimates export space conservatively, warns with roughly 512 MiB above its reserve, and stops writing with roughly 128 MiB above that reserve. These estimates are not reservations; another process or filesystem error can still exhaust the volume. Synchronization reduces the risk of data loss but cannot guarantee survival of power loss or hardware failures.

## Filename templates

In **Preferences → Filename template…**, enter a text pattern. TapeBar substitutes variables when each new file begins. The extension is automatic, so leave it out of the template.

Examples:

| Template | Example output |
| --- | --- |
| `Messenger_{app}_{date}_{time}` | `Messenger_Brave Browser_2026-12-28_10-20-30.m4a` |
| `%Y-%m-%d_%H-%M-%S_{source}` | `2026-12-28_10-20-30_app-mic.m4a` |
| `Interview_{date}_{counter}` | `Interview_2026-12-28_003.m4a` |
| `Call` | `Call.m4a`, then `Call-001.m4a` if already present |

Named variables:
- `{date}` → local YYYY-MM-DD; `{time}` → HH-MM-SS.
- `{year}`, `{month}`, `{day}`, `{hour}`, `{minute}`, `{second}`.
- `{source}` → system, app, mic, system-mic or app-mic.
- `{app}` → selected app name; `System audio` or `Microphone` when no app is selected.
- `{mode}` → manual, sound, or schedule.
- `{counter}` → file number within this capture session (001, 002...).
- `{id}` → eight random characters.
- `{format}` → wav or m4a (extension is still appended).

The date codes `%Y %y %m %d %H %M %S %a %A %b %B %%` (year, month, day, time, weekday/month names, literal %) are also supported. A colon is safely replaced with a hyphen; path separators are rejected. Unknown variables are rejected. Names are sanitized and bounded to a safe path-component length. When a filename already exists, a numerical suffix is chosen instead of overwriting it in normal usage. The preview uses the current date and sample counter/mode/ID; actual values are computed at file start.

## Other operation

**Sound detection:** set threshold in dBFS and quiet hold. When recording on sound, the tool either finishes each file and waits for the next sound, or pauses the current file during prolonged silence. Quiet gaps up to the configured hold are retained; up to 0.75 s pre-roll is kept. With a mixed source, the combined signal gates both sides. Use manual mode for calls if you need all pauses.

**Global shortcuts:** opt in under Preferences. Control+Option+Command+R starts/stops manual recording, Control+Option+Command+P pauses/resumes. Disable to remove only TapeBar's shortcuts. A pending schedule is not cancelled by the start/stop shortcut.

**Schedules:** set a one-time local date and time. Keep Hammerspoon running and the Mac awake; a start missed by more than a minute is skipped. A time limit measures wall-clock time from capture start, including waiting and paused time. Schedule does not persist across reloads.

**Output folder:** default `~/Music/TapeBar`. Choose a different folder, open it in Finder or reveal the last saved file. Settings stay in Hammerspoon's config directory.

**Warnings:** manual capture warns once after eight seconds without signal/buffers. Sound-armed silence is expected, so no intrusive warning is issued while waiting for sound. Saved silent files are flagged but retained. The cassette icon is idle, red filled circle is recording, ear is armed, pause circle is paused, clock is scheduled, hourglass is finishing, and warning triangle indicates a failed/possibly incomplete recording.

## Do something with each recording

Set `onSaved` in your Hammerspoon config to a function, and TapeBar calls it with each recording once the finished file is in your recordings folder:

```js
hs.spoons.use("TapeBar", {
  source: "similegian/TapeBar",
  start: true,
  config: {
    onSaved: recording => console.log("Saved " + recording.path)
  }
})
```

| Property | Value |
| --- | --- |
| `path` | Full path of the file |
| `source` | `system`, `app`, `mic`, `system-mic` or `app-mic` |
| `app` | Name of the selected application, or `null` for other sources |
| `layout` | `mixed` or `separate` ([separate sides](#separate-sides)), or `null` if only one input was recorded |
| `hasSignal` | `false` if the file is silent |
| `recovered` | `true` if you recovered it after an interruption. `source`, `app` and `hasSignal` are then `null`, because they are not known. `layout` is kept, except for recordings made before version 0.7.1. |

With sound detection, each split file gets its own call, and the next one may already be recording. If your function fails, the error is in the Hammerspoon console and the recording is not affected. It does not run for a recording that is finished because you quit Hammerspoon or reload its config; the file is still saved.

### Example: transcribe on your Mac

This writes a text file next to each recording, without sending audio anywhere. TapeBar itself does not need any of these tools.

**1. Install the tools** with [Homebrew](https://brew.sh):

```sh
brew install ffmpeg whisper-cpp
```

**2. Download the models:** a Whisper model for English (148 MB) and a small speech detector that skips silence.

```sh
mkdir -p ~/models
curl -L -o ~/models/ggml-base.en.bin https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-base.en.bin
curl -L -o ~/models/ggml-silero-v5.1.2.bin https://huggingface.co/ggml-org/whisper-vad/resolve/main/ggml-silero-v5.1.2.bin
```

**3. Edit your config.** In `~/.config/Hammerspoon2/init.js`, replace your TapeBar entry with this. Change `you` in `models` to your user name. On an Intel Mac, change `bin` to `/usr/local/bin/`.

```js
async function transcribe(recording) {
  console.log("Saved " + recording.path);
  if (recording.hasSignal === false) return;
  const bin = "/opt/homebrew/bin/";
  const models = "/Users/you/models/";
  const base = recording.path.replace(/\.[^.]+$/, "");
  if (hs.fs.exists(base + ".txt")) throw new Error("There is already a transcript: " + base + ".txt");
  // Transcribe each side on its own, so that a loud one cannot hide a quiet one.
  const sides = recording.layout === "separate"
    ? [["Me: ", "pan=mono|c0=c0"], ["Them: ", "pan=mono|c0=c1"]]
    : [["", "anull"]];
  const lines = [];
  for (const [who, filter] of sides) {
    const part = base + ".transcribing";
    try {
      await hs.task.runAsync(bin + "ffmpeg", ["-v", "error", "-i", recording.path, "-af", filter, "-ar", "16000", part + ".wav"]);
      await hs.task.runAsync(bin + "whisper-cli", ["-m", models + "ggml-base.en.bin", "-f", part + ".wav",
        "--vad", "-vm", models + "ggml-silero-v5.1.2.bin", "-vp", "200", "-oj", "-of", part]);
      for (const line of JSON.parse(hs.fs.read(part + ".json")).transcription)
        lines.push({ at: line.offsets.from, text: who + line.text.trim() });
    } finally {
      await hs.task.runAsync("/bin/rm", ["-f", part + ".wav", part + ".json"]);
    }
  }
  lines.sort((a, b) => a.at - b.at);
  if (!hs.fs.write(base + ".txt", lines.map(line => line.text).join("\n") + "\n")) throw new Error("Could not save " + base + ".txt");
  console.log("Transcribed " + base + ".txt");
}

hs.spoons.use("TapeBar", {
  source: "similegian/TapeBar",
  start: true,
  config: { onSaved: transcribe }
})
```

**4. Reload.** Choose **Reload Config** from the Hammerspoon menu.

**5. Choose the channels.** For a call, select **Channels → Mic left, playback right** in TapeBar, so that the transcript shows who is speaking.

**6. Try it.** Record a video talking in your browser for about 15 seconds, pause it, say a sentence yourself and stop the recording. The Hammerspoon console shows `Saved …`, then `Transcribed …`. Open the `.txt` file next to the recording: the video's lines start with `Them:` and yours with `Me:`.

If it fails, the console shows a line starting `TapeBar: onSaved failed` with the reason.

- `Them:` is everything the application played, so everyone else in a group call shares it.
- Mixed and single-source recordings are transcribed too, without `Me:` and `Them:`. In a mixed recording, a much quieter voice can be missed.
- For other languages, download a model without `.en` in its name, use it in the code, and add `"-l", "auto"` to the `whisper-cli` arguments.
- A long call takes a while, and temporarily needs up to about 230 MB per hour.
- Transcripts contain mistakes. Check anything important against the recording.

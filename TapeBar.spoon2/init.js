"use strict";

const VERSION = JSON.parse(hs.fs.read(__dirname + "/spoon.json")).version;

const helper = __dirname + "/TapeBarHelper.app/Contents/MacOS/TapeBar";
const settingsPath = hs.appinfo.configDir + "/tapebar-settings.json";
const defaults = { source: "system", appBundle: null, appName: null, microphone: null, format: "m4a",
  directory: "~/Music/TapeBar", threshold: -35, quiet: 3, silence: "split", duration: 0, filenamePrefix: "TapeBar", filenameTemplate: "TapeBar_{date}_{time}_{id}", bitrate: 96, speakerGain: 0.5, micGain: 0.5, layout: "mixed", permissionGuideSeen: false, hotkeys: false };

const bitrates = [[64,"Speech, voice notes"],[96,"Calls, videos, everyday use"],[128,"Music"],[192,"High-quality music"]];
const validPrefix = value => typeof value === "string" && /^[A-Za-z0-9][A-Za-z0-9 _.-]{0,47}$/.test(value);
const namedTokens = ["date","time","year","month","day","hour","minute","second","source","app","mode","counter","id","format"];
const percentTokens = ["%Y","%y","%m","%d","%H","%M","%S","%a","%A","%b","%B","%%"];
const tokenPattern = /\{[a-z]+\}|%[A-Za-z%]/g;
function validTemplate(t) {
  if (typeof t !== "string" || t.trim() !== t || !t || /[\/\\\p{Cc}\p{Cf}]/u.test(t)) return false;
  let bytes = 0;
  for (const c of t) { const n=c.codePointAt(0); bytes+=n<128?1:n<2048?2:n<65536?3:4; }
  if (bytes>160) return false;
  let invalid=false;
  const rest=t.replace(tokenPattern, token=>{
    if (token[0]==="{" ? !namedTokens.includes(token.slice(1,-1)) : !percentTokens.includes(token)) invalid=true;
    return "";
  });
  return !invalid && !/[{}%]/.test(rest);
}
function previewName(t, settings) {
  const d = new Date(), pad = n=>String(n).padStart(2,"0");
  const y=String(d.getFullYear()), m=pad(d.getMonth()+1), day=pad(d.getDate()), h=pad(d.getHours()), min=pad(d.getMinutes()), sec=pad(d.getSeconds());
  const dayLong=["Sunday","Monday","Tuesday","Wednesday","Thursday","Friday","Saturday"][d.getDay()];
  const monthLong=["January","February","March","April","May","June","July","August","September","October","November","December"][d.getMonth()];
  const values={
    "{date}":y+"-"+m+"-"+day,"{time}":h+"-"+min+"-"+sec,"{year}":y,"{month}":m,"{day}":day,
    "{hour}":h,"{minute}":min,"{second}":sec,"{source}":settings.source,"{app}":settings.source.startsWith("app")?(settings.appName||"Application"):settings.source==="mic"?"Microphone":"System audio",
    "{mode}":"manual","{counter}":"001","{id}":"A1B2C3D4","{format}":settings.format,
    "%Y":y,"%y":y.slice(-2),"%m":m,"%d":day,"%H":h,"%M":min,"%S":sec,"%a":dayLong.slice(0,3),"%A":dayLong,
    "%b":monthLong.slice(0,3),"%B":monthLong,"%%":"%"
  };
  return t.replace(tokenPattern,k=>values[k]||k).replace(/[\/\\:*?"<>|\x00-\x1f\x7f]/g,"-").replace(/^[.\s]+|[.\s]+$/g,"");
}
const signalFloor = -100;
const signalGraceMS = 8000;
const meterGlyphs = ["▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"];
function meterGlyph(db) {
  if (!Number.isFinite(db) || db <= -60) return meterGlyphs[0];
  return meterGlyphs[Math.round(Math.max(0, Math.min(1, (db + 60) / 60)) * 7)];
}
function meterBar(db) {
  const filled = Number.isFinite(db) ? Math.round(Math.max(0, Math.min(1, (db + 60) / 60)) * 10) : 0;
  return "▰".repeat(filled) + "▱".repeat(10 - filled);
}

function validMicrophone(value) {
  return value && typeof value.uid === "string" && value.uid.length > 0 && value.uid.length <= 4096 &&
    !value.uid.includes("\x00") && typeof value.name === "string" && value.name.trim().length > 0;
}
function loadSettings() {
  try {
    // A missing settings file is normal before the first preference change.
    // hs.fs.read itself reports an error on a missing path, even inside try/catch.
    if (typeof hs.fs.exists === "function" && !hs.fs.exists(settingsPath)) return { ...defaults };
    const saved = JSON.parse(hs.fs.read(settingsPath) || "{}");
    return {
      source: ["system", "mic", "app", "system-mic", "app-mic"].includes(saved.source) ? saved.source : defaults.source,
      appBundle: typeof saved.appBundle === "string" ? saved.appBundle : null,
      appName: typeof saved.appName === "string" ? saved.appName : null,
      microphone: validMicrophone(saved.microphone) ? {uid:saved.microphone.uid,name:saved.microphone.name} : null,
      format: ["wav","m4a"].includes(saved.format) ? saved.format : defaults.format,
      directory: typeof saved.directory === "string" && /^(\/|~\/)/.test(saved.directory) ? saved.directory : defaults.directory,
      threshold: Number.isFinite(saved.threshold) && saved.threshold >= -80 && saved.threshold <= -5 ? saved.threshold : defaults.threshold,
      quiet: Number.isFinite(saved.quiet) && saved.quiet >= 0.5 && saved.quiet <= 120 ? saved.quiet : defaults.quiet,
      silence: saved.silence === "pause" ? "pause" : "split",
      duration: Number.isInteger(saved.duration) && saved.duration >= 0 && saved.duration <= 1440 ? saved.duration : defaults.duration,
      filenamePrefix: validPrefix(saved.filenamePrefix) ? saved.filenamePrefix : defaults.filenamePrefix,
      filenameTemplate: validTemplate(saved.filenameTemplate) ? saved.filenameTemplate : (validPrefix(saved.filenamePrefix)?saved.filenamePrefix:defaults.filenamePrefix)+"_{date}_{time}_{id}",
      bitrate: bitrates.some(([kbps]) => kbps === saved.bitrate) ? saved.bitrate : defaults.bitrate,
      speakerGain: [0.25,0.5,0.75,1].includes(saved.speakerGain) ? saved.speakerGain : 0.5,
      micGain: [0.25,0.5,0.75,1].includes(saved.micGain) ? saved.micGain : 0.5,
      layout: saved.layout === "separate" ? "separate" : "mixed",
      permissionGuideSeen: saved.permissionGuideSeen === true,
      hotkeys: saved.hotkeys === true
    };
  } catch (e) { return { ...defaults }; }
}

function makeController() {
  let settings = loadSettings(), menuBar = null, task = null, schedule = null, scheduleTimer = null;
  let phase = "Ready", currentMode = null, lastFile = null, lastError = null, db = null, seconds = 0, packetTime = 0;
  let temporaryAppPID = null, otherCopies = new Set(), stopping = false;
  let checkpointSeconds = null, diskWarning = null;
  let recoveries = [], recoveryLoading = false, recovering = false, recoveryScanAt = null;
  let recoveryScanError = null, recoveryGeneration = 0, recoveryReport = false;
  const announcedRecoveries = new Set();
  let monitorTimer = null, captureStarted = null, signalSeen = false, warningRaised = false;
  let lastWarning = null, silentFiles = 0, filesSaved = 0, encodingWarning = null;
  let mix = null, micLost = false, mixSummary = null, mixTime = 0, actualMicrophone = null;
  // The selected application has not played anything yet, and when it first did.
  let waitingForApp = false, playbackSince = null;
  let microphones = [], defaultMicUID = null, microphoneListAt = null, microphoneListError = null;
  let micListLoading = false, micListGeneration = 0;
  let permissionDialog = null, permissionDialogOpen = false, dialogGeneration = 0;
  let shortcuts = [], displayedSymbol = undefined;
  const iconCache = {};
  const colorCache = {};
  const divider = { title: "-" };
  const info = title => ({ title, disabled: true });
  const item = (title, fn) => ({ title, fn });
  const fmtTime = s => [Math.floor(s / 60), Math.floor(s % 60)].map(n => String(n).padStart(2,"0")).join(":");
  const basename = p => p.split("/").pop();
  const active = () => task !== null || schedule !== null || recovering;
  const mixed = () => settings.source === "system-mic" || settings.source === "app-mic";
  const usesApp = () => settings.source === "app" || settings.source === "app-mic";
  const usesMicrophone = () => settings.source === "mic" || mixed();

  // A separate, read-only helper invocation. No capture or permission prompt.
  // Refresh on opening the idle menu if the cached list is more than 5s old.
  function refreshMicrophones(force = false) {
    if (!menuBar || active() || micListLoading ||
        (!force && microphoneListAt !== null && Date.now()-microphoneListAt < 5000)) return;
    micListLoading = true;
    const generation = ++micListGeneration;
    const completeError = error => {
      if (generation !== micListGeneration) return;
      micListLoading = false; microphoneListAt = Date.now();
      microphoneListError = String(error.message || error);
      console.warn("TapeBar: " + microphoneListError);
    };
    try {
      hs.task.runAsync(helper, ["--list-microphones"]).then(result => {
        if (generation !== micListGeneration) return;
        const list = JSON.parse(result.stdout);
        if (!Array.isArray(list.devices)) throw new Error(list.error || "Invalid microphone list");
        microphones = list.devices.filter(validMicrophone)
          .filter((mic, i, all) => all.findIndex(d => d.uid === mic.uid) === i)
          .map(mic => ({uid:mic.uid,name:mic.name}));
        defaultMicUID = typeof list.defaultUID === "string" ? list.defaultUID : null;
        micListLoading = false; microphoneListAt = Date.now(); microphoneListError = null;
      }).catch(completeError);
    } catch (error) { completeError(error); }
  }
  function microphoneMenu() {
    const defaultMic = microphones.find(mic => mic.uid === defaultMicUID);
    const selected = settings.microphone;
    const available = selected && microphones.some(mic => mic.uid === selected.uid);
    const known = microphoneListAt !== null && !microphoneListError;
    const defaultName = defaultMic && known ? "System default (" + defaultMic.name + ")" : "System default";
    const name = selected ? selected.name + (known && !available ? " (unavailable)" : "") : defaultName;
    const entries = [{title:defaultName,checked:!selected,fn:()=>set("microphone",null)},divider];
    if (selected && known && !available) entries.push({title:selected.name + " (unavailable)",checked:true,disabled:true});
    if (microphoneListError) entries.push(info("Could not list microphones"));
    else if (micListLoading && !known) entries.push(info("Loading devices…"));
    else if (known && !microphones.length) entries.push(info("No input devices found"));
    if (!microphoneListError) {
      for (const mic of microphones) {
        const sameName = microphones.filter(d => d.name === mic.name);
        const title = sameName.length > 1 ? mic.name + " (" + (sameName.findIndex(d => d.uid === mic.uid)+1) + ")" : mic.name;
        entries.push({title,checked:!!selected && selected.uid === mic.uid,fn:()=>set("microphone",mic)});
      }
    }
    entries.push(divider, item("Refresh microphone list", () => refreshMicrophones(true)));
    return submenu("Microphone: " + name, entries);
  }
  const alert = text => {
    console.log("TapeBar: " + text);
    try { hs.ui.alert(text).duration(4).show(); } catch (_) {}
  };
  // Messages about a live recording must never pile up on screen.
  const recentNotices = new Map();
  function notice(text) {
    const now = Date.now(), last = recentNotices.get(text);
    if (last !== undefined && now - last < 15000) { console.log("TapeBar (repeated): " + text); return; }
    recentNotices.set(text, now);
    alert(text);
  }
  // Discover only unlocked journals in the selected output folder. No capture
  // permissions are needed; the helper holds an exclusive lock while writing or exporting.
  // `report` tells the user the outcome, for a check they asked for: the menu
  // has closed by then, and an open menu cannot update itself.
  function refreshRecoveries(force = false, report = false) {
    if (report) recoveryReport = true;
    if (!menuBar || active() || recoveryLoading ||
        (!force && recoveryScanAt !== null && Date.now() - recoveryScanAt < 5000)) return;
    recoveryLoading = true;
    const generation = ++recoveryGeneration;
    const directory = settings.directory;
    const failed = error => {
      if (generation !== recoveryGeneration) return;
      recoveryLoading = false; recoveryScanAt = Date.now();
      recoveryScanError = String(error.message || error);
      console.warn("TapeBar recovery: " + recoveryScanError);
      if (recoveryReport && menuBar) alert("Could not check for interrupted recordings: " + recoveryScanError);
      recoveryReport = false;
    };
    try {
      hs.task.runAsync(helper, ["--list-recoveries",directory]).then(result => {
        if (generation !== recoveryGeneration || settings.directory !== directory) return;
        const list = JSON.parse(result.stdout);
        if (!Array.isArray(list.recoveries)) throw new Error(list.error || "Invalid recovery list");
        recoveries = list.recoveries.filter(r => r && typeof r.id === "string" &&
          typeof r.name === "string" && typeof r.path === "string" &&
          Number.isInteger(r.checkpoints) && r.checkpoints >= 0);
        recoveryLoading = false; recoveryScanAt = Date.now(); recoveryScanError = null;
        const fresh = recoveries.filter(r => !announcedRecoveries.has(r.id));
        for (const r of fresh) announcedRecoveries.add(r.id);
        if (menuBar && (fresh.length || (recoveryReport && recoveries.length)))
          alert((recoveryReport ? recoveries : fresh).length + " interrupted recording(s) found. Open TapeBar to recover.");
        else if (menuBar && recoveryReport) alert("No interrupted recordings found.");
        recoveryReport = false;
        render();
      }).catch(failed);
    } catch (error) { failed(error); }
  }
  // The user's own code: whatever it does must not affect recording or the menu.
  function notifySaved(recording) {
    const callback = controller.onSaved;
    if (callback === null || callback === undefined) return;
    const failed = error => {
      // A failed hs.task only says its exit status; the reason is in its output.
      const output = typeof error?.stderr === "string" ? error.stderr.trim().slice(0,2000) : "";
      console.error("TapeBar: onSaved failed: " + String(error?.message || error) + (output ? "\n" + output : ""));
    };
    try {
      if (typeof callback !== "function") throw new Error("it must be a function");
      Promise.resolve(callback(recording)).catch(failed);
    } catch (error) { failed(error); }
  }
  function recoverRecording(recording, asWAV = false) {
    if (!menuBar || active() || permissionDialogOpen || recording.checkpoints === 0) return;
    recoveryGeneration++; recoveryLoading = false; recovering = true;
    phase = "Finishing…"; lastError = null; lastWarning = null; render();
    const args = ["--recover",settings.directory,recording.id];
    if (asWAV) args.push("--wav");
    const finished = () => {
      recovering = false;
      if (menuBar) { phase = "Ready"; render(); refreshRecoveries(true); }
    };
    const failed = error => {
      lastError = String(error.message || error);
      if (menuBar) alert("Recovery failed: " + lastError + " Original checkpoints kept.");
      finished();
    };
    try {
      hs.task.runAsync(helper,args).then(result => {
        const response = JSON.parse(result.stdout);
        if (typeof response.path !== "string") throw new Error(response.error || "Invalid recovery response");
        lastFile = response.path;
        lastWarning = typeof response.warning === "string" ? response.warning : null;
        recoveries = recoveries.filter(r => r.id !== recording.id);
        if (menuBar) alert("Recovered " + basename(lastFile) + (lastWarning ? ". " + lastWarning : ""));
        finished();
        // The checkpoints only say how the channels are used.
        const layout = ["mixed","separate"].includes(response.layout) ? response.layout : null;
        notifySaved({path:response.path, source:null, app:null, layout, hasSignal:null, recovered:true});
      }).catch(failed);
    } catch (error) { failed(error); }
  }
  function discardRecovery(recording) {
    if (!menuBar || active()) return;
    const directory = settings.directory;
    hs.ui.dialog("Move interrupted recording to the Trash?")
      .informativeText(recording.name + (recording.checkpoints ? " contains recoverable audio." :
        recording.unreadable ? " cannot be read by TapeBar, but its folder may contain playable audio. Open the checkpoint folder and check it first." : " has no sealed checkpoints."))
      .buttons(["Move to Trash","Cancel"]).onButton(index => {
        if (index !== 0 || !menuBar || active()) return;
        const failed = error => alert("Could not discard recording: " + String(error.message || error));
        try {
          hs.task.runAsync(helper,["--discard",directory,recording.id]).then(result => {
            const response = JSON.parse(result.stdout);
            if (response.error) throw new Error(response.error);
            recoveries = recoveries.filter(r => r.id !== recording.id);
            render(); refreshRecoveries(true);
          }).catch(failed);
        } catch (error) { failed(error); }
      }).show();
  }
  function recoveryMenu() {
    const openFolderItem = r => item("Open checkpoint folder", () => hs.task.runAsync("/usr/bin/open",[r.path]).catch(e=>alert(e.message)));
    const entries = recoveries.map(r => ({
      title: r.name + (r.unreadable ? " (may contain audio)" : " (" + r.checkpoints + (r.checkpoints === 1 ? " checkpoint)" : " checkpoints)")),
      menu: r.unreadable ? [
        info("Recording details are damaged or incomplete"), info("The folder may still contain playable WAV files"),
        openFolderItem(r), item("Move to Trash…", () => discardRecovery(r))
      ] : [
        ...(r.checkpoints ? [item("Recover recording", () => recoverRecording(r)),
          item("Recover as WAV", () => recoverRecording(r, true))] : [info("No sealed checkpoints yet")]),
        ...(r.unsealed ? [info("May contain an unsealed audio tail")] : []),
        openFolderItem(r),
        item("Move to Trash…", () => discardRecovery(r))
      ]
    }));
    if (!entries.length) entries.push(info(recoveryScanError ? "Could not check for recordings" :
      recoveryScanAt === null ? "Checking…" : "No interrupted recordings found"));
    entries.push(divider,item("Check again", () => refreshRecoveries(true, true)));
    return submenu("Recover interrupted recording" + (recoveries.length ? " (" + recoveries.length + ")" : "…"),entries);
  }

  function set(key, value) {
    if (active()) return;
    settings[key] = value;
    try {
      if (hs.fs.write(settingsPath, JSON.stringify(settings, null, 2)) === false) console.warn("TapeBar: could not save settings");
    } catch (e) { console.warn("TapeBar: " + e.message); }
    if (key === "directory") {
      recoveryGeneration++; recoveryLoading = false; recoveryScanAt = null; recoveries = [];
      recoveryScanError = null;
      refreshRecoveries(true);
    }
    render();
  }
  function captureIssue(now = Date.now()) {
    if (!task || !["Recording", "Listening for sound", "Waiting for sound"].includes(phase) ||
        captureStarted === null || now - captureStarted < signalGraceMS) return null;
    // An application on its own delivers nothing until it plays.
    if (!mixed() && (waitingForApp || (playbackSince !== null && now - playbackSince < signalGraceMS))) return null;
    if (!packetTime || now - packetTime > 5000) return "No recent audio buffers";
    if (!signalSeen && db !== null && db <= signalFloor) return "No audio signal detected yet";
    return null;
  }

  function sourceHint() {
    return settings.source === "mic"
      ? "Check the selected microphone, input level and permission."
      : mixed() ? "Check audio sources and permissions."
      : "Check source and audio permission.";
  }

  // The other input keeps the recording alive, so a lost microphone needs its own check.
  function microphoneIssue() {
    return mixed() && ["Recording","Listening for sound","Waiting for sound"].includes(phase) && mix &&
      Date.now()-mixTime <= 5000 && mix.micSeen && mix.micRecent === false ? "Microphone stopped delivering audio" : null;
  }

  // The helper announces lost playback itself; this only marks the menu bar.
  function playbackIssue() {
    return mixed() && ["Recording","Listening for sound","Waiting for sound"].includes(phase) && mix &&
      Date.now()-mixTime <= 5000 && mix.speakerSeen && mix.speakerRecent === false ? "Playback stopped arriving" : null;
  }

  // Which inputs of a mixed recording have been silent since they could be heard.
  function silentInputs(now = Date.now()) {
    if (!mixed() || !mix || now-mixTime > 5000 || captureStarted === null || now-captureStarted < signalGraceMS) return null;
    const playback = !mix.speakerSeen && !waitingForApp && now-(playbackSince ?? captureStarted) >= signalGraceMS;
    return playback || !mix.micSeen ? {playback, microphone:!mix.micSeen} : null;
  }

  function updateMonitor() {
    const issue = captureIssue(), lost = microphoneIssue();
    if (lost && !micLost) notice(lost + ". Check your input device.");
    micLost = !!lost;
    // A quiet input is expected in sound-activated mode. Show status there, not an alert.
    if (issue && phase === "Recording" && currentMode === "manual" && !warningRaised) {
      warningRaised = true;
      alert(issue + ". " + sourceHint());
    }
    render();
  }

  function stopMonitor() {
    if (monitorTimer) monitorTimer.stop();
    monitorTimer = null;
  }

  function render() {
    if (!menuBar) return;
    const waiting = phase === "Listening for sound" || phase === "Waiting for sound";
    const captureProblem = captureIssue();
    const mixProblem = ["Recording","Listening for sound","Waiting for sound"].includes(phase) && silentInputs() ? "One or both call inputs have no signal yet" : null;
    const issue = captureProblem || microphoneIssue() || playbackIssue() || mixProblem;
    const recent = packetTime && Date.now() - packetTime <= 5000;
    let symbol = "tapebar-cassette", fallback = "♪", title = "", color = null;
    if (phase === "Recording") {
      symbol = "record.circle.fill"; fallback = "●";
      title = fmtTime(seconds) + " " + (recent ? meterGlyph(db) : "–") + (issue ? " !" : "");
      color = "#FF453A";
    } else if (waiting) {
      symbol = "ear"; fallback = "◉"; title = recent ? meterGlyph(db) : "–";
      color = "#E5A000";
    } else if (phase === "Paused") {
      symbol = "pause.circle"; fallback = "Ⅱ"; title = fmtTime(seconds);
    } else if (phase === "Scheduled") {
      symbol = "clock"; fallback = "◷";
    } else if (phase === "Starting…" || phase === "Finishing…") {
      symbol = "hourglass"; fallback = "◌";
    } else if (lastError || lastWarning) {
      symbol = "exclamationmark.triangle"; fallback = "♪ !";
    }
    // Use an original, monochrome version of the project logo when idle.
    // Native symbols remain in use for operational states, so the recording
    // indicator continues to change exactly as before.
    let hasImage = false;
    try {
      if (typeof HSImage !== "undefined" && typeof menuBar.setIcon === "function") {
        if (!(symbol in iconCache)) {
          if (symbol === "tapebar-cassette") {
            let cassette = null;
            try {
              if (typeof HSImage.fromPath === "function" && typeof HSSize !== "undefined") {
                cassette = HSImage.fromPath(__dirname + "/assets/cassette-template.png");
                if (cassette) {
                  // HSImage.size replaces its underlying NSImage. Set the
                  // template flag AFTER resizing, or the black PNG is drawn
                  // as-is and becomes nearly invisible on a dark menu bar.
                  cassette.size = new HSSize(20, 15);
                  cassette.template = true;
                  // If this Hammerspoon build can't use a template image,
                  // use a native symbol so the idle item is still visible.
                  if (cassette.template !== true) cassette = null;
                }
              }
            } catch (_) { cassette = null; }
            // Older Hammerspoon 2 builds or a missing asset still get an icon.
            iconCache[symbol] = cassette || HSImage.fromSymbol("recordingtape") || HSImage.fromSymbol("waveform");
          } else iconCache[symbol] = HSImage.fromSymbol(symbol);
        }
        hasImage = !!iconCache[symbol];
        if (displayedSymbol !== symbol) {
          menuBar.setIcon(hasImage ? iconCache[symbol] : null);
          displayedSymbol = symbol;
        }
      }
    } catch (_) { hasImage = false; }
    menuBar.title = hasImage ? title : [fallback, title].filter(Boolean).join(" ");
    try {
      if (typeof HSColor !== "undefined") {
        if (color && !(color in colorCache)) colorCache[color] = HSColor.hex(color);
        menuBar.titleColor = color ? colorCache[color] : null;
      }
    } catch (_) {}
    menuBar.setTooltip("TapeBar — " + phase + (issue ? " · " + issue : ""));
  }

  function openPermissionSettings() {
    // Open the relevant settings pane; no attempt to change permissions automatically.
    hs.task.runAsync("/usr/bin/open", ["x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture"])
      .catch(() => alert("Open System Settings → Privacy & Security → Screen & System Audio Recording."));
  }

  function showPermissionGuide(continuation = null) {
    if (permissionDialogOpen) return false;
    permissionDialogOpen = true;
    const generation = ++dialogGeneration;
    const instructions = "Enable Hammerspoon 2 under System Audio Recording Only, then restart Hammerspoon. If already enabled, continue.";
    try {
      const dialog = hs.ui.dialog("System audio recording permission")
        .informativeText(instructions)
        .buttons(continuation ? ["Continue", "Open Settings", "Cancel"] : ["Open Settings", "Close"])
        .onButton(index => {
          if (generation !== dialogGeneration) return;
          permissionDialogOpen = false; permissionDialog = null;
          if (!menuBar) return;
          if (continuation && index === 0) {
            set("permissionGuideSeen", true);
            continuation();
          } else if ((continuation && index === 1) || (!continuation && index === 0)) openPermissionSettings();
        });
      // Retain the object for clean cancellation while the Spoon is stopped.
      permissionDialog = dialog;
      dialog.show();
      return true;
    } catch (e) {
      permissionDialogOpen = false; permissionDialog = null;
      alert("Could not show permission guide: " + e.message);
      return false;
    }
  }

  function withPermissionGuide(continuation) {
    if (settings.source !== "mic" && !settings.permissionGuideSeen) return showPermissionGuide(continuation);
    return continuation();
  }

  function applications() {
    return hs.application.runningApplications().filter(a => a.kind === "standard" && a.name && a.pid)
      .sort((a,b) => a.name.localeCompare(b.name));
  }
  // Running copies of the selected application. Several can share a bundle identifier.
  function selectedApps() {
    return applications().filter(a => settings.appBundle ? a.bundleID === settings.appBundle : a.pid === temporaryAppPID);
  }
  // The copy the user picked while it runs. After it quits, follow a restart, but
  // never switch to another copy that was already running alongside it.
  function resolvePID() {
    if (!usesApp()) return null;
    const matches = selectedApps();
    if (matches.some(a => a.pid === temporaryAppPID)) {
      otherCopies = new Set(matches.map(a => a.pid).filter(pid => pid !== temporaryAppPID));
      return temporaryAppPID;
    }
    return matches.length === 1 && !otherCopies.has(matches[0].pid) ? matches[0].pid : null;
  }
  // While a schedule waits, keep track of a restarted copy and of any others that
  // open, so that one of those is not mistaken for a restart later.
  function followApplication() {
    const pid = resolvePID();
    if (pid !== null) temporaryAppPID = pid;
    return pid;
  }
  function applicationProblem() {
    const matches = selectedApps(), name = settings.appName || "this application";
    if (matches.length > 1) return "Several copies of " + name + " are running. Select the one to record under Source.";
    if (matches.length) return "The selected copy of " + name + " has quit. Select the one to record under Source.";
    return "Open and select the application to record.";
  }

  function startRecording(mode = "manual") {
    if (active() || !menuBar || permissionDialogOpen) return false;
    return withPermissionGuide(() => launchRecording(mode));
  }

  function launchRecording(mode = "manual") {
    if (active() || !menuBar) return false;
    const pid = resolvePID();
    if (usesApp() && pid == null) {
      const problem = applicationProblem();
      // Nobody may be watching when a schedule starts, so keep it in the menu.
      if (mode === "schedule") { lastError = "Scheduled recording did not start. " + problem; alert(lastError); render(); }
      else alert(problem);
      return false;
    }

    lastError = null; lastWarning = null; db = null; seconds = 0; packetTime = 0; lastFile = null;
    captureStarted = null; signalSeen = false; warningRaised = false; silentFiles = 0; filesSaved = 0; encodingWarning = null; mix = null; micLost = false; mixSummary = null; mixTime = 0; actualMicrophone = null; waitingForApp = false; playbackSince = null;
    checkpointSeconds = null; diskWarning = null;
    currentMode = mode === "schedule" ? "manual" : mode; phase = "Starting…"; render();
    const args = ["--source",settings.source,"--format",settings.format,"--directory",settings.directory,
      "--mode",mode,"--threshold",String(settings.threshold),"--quiet",String(settings.quiet),
      "--silence",settings.silence,"--duration",String(settings.duration),"--template",settings.filenameTemplate,"--bitrate",String(settings.bitrate),
      "--speaker-gain",String(settings.speakerGain),"--mic-gain",String(settings.micGain)];
    if (pid != null) args.push("--pid", String(pid));
    if (mixed()) args.push("--layout",settings.layout);
    if (usesMicrophone() && settings.microphone) args.push("--microphone-uid", settings.microphone.uid);
    let pending = "", stderr = ""; stopping = false;
    const details = {source:settings.source, app:usesApp() ? settings.appName : null, layout:mixed() ? settings.layout : null};
    const receive = (stream, data) => {
      if (stream === "stderr") { stderr = (stderr + data).slice(-4000); return; }
      pending += data;
      let idx;
      while ((idx = pending.indexOf("\n")) >= 0) {
        const line = pending.slice(0, idx); pending = pending.slice(idx + 1);
        if (!line.trim()) continue;
        try {
          const msg = JSON.parse(line);
          if (msg.event === "state" && !stopping && msg.state !== "Ready") {
            phase = msg.state;
            if (captureStarted === null && ["Recording","Listening for sound","Waiting for sound"].includes(phase)) captureStarted = Date.now();
          }
          if (msg.event === "meter") {
            if (Number.isFinite(msg.db)) {
              db = Math.max(-120, Math.min(0, msg.db)); packetTime = Date.now();
              signalSeen = signalSeen || msg.signalSeen === true || db > signalFloor;
            }
            if (Number.isFinite(msg.seconds) && msg.seconds >= 0) seconds = msg.seconds;
          }
          if (msg.event === "fileOpened") checkpointSeconds = null;
          if (msg.event === "checkpoint" && Number.isFinite(msg.seconds) && msg.seconds >= 0)
            checkpointSeconds = msg.seconds;
          if (msg.event === "diskWarning" && typeof msg.message === "string") {
            diskWarning = msg.message;
            alert(diskWarning);
          }
          if (msg.event === "microphoneDevice" && typeof msg.name === "string") actualMicrophone = msg;
          // The recording continues, so tell the user now rather than at the end.
          if (msg.event === "inputChanged" && typeof msg.message === "string") notice(msg.message);
          if (msg.event === "diagnostic" && typeof msg.message === "string") console.log("TapeBar: " + msg.message);
          if (msg.event === "playbackWaiting") {
            waitingForApp = msg.waiting === true;
            if (waitingForApp) notice((settings.appName || "The application") + " is not playing audio yet. " +
              (mixed() ? "Recording your microphone; playback joins when it starts." : "Recording begins when it does."));
            else playbackSince = Date.now();
          }
          if (msg.event === "mixMeter") { mix = msg; mixTime = Date.now(); }
          if (msg.event === "mixSummary") mixSummary = msg;
          if (msg.event === "warning" && typeof msg.message === "string") {
            encodingWarning = msg.message;
            console.warn("TapeBar: " + encodingWarning);
          }
          if (msg.event === "encoding" && (phase === "Finishing…" || stopping)) phase = "Finishing…";
          if (msg.event === "saved" && typeof msg.path === "string") {
            lastFile = msg.path; filesSaved++;
            if (msg.hasSignal === false) silentFiles++;
          }
          if (msg.event === "error") { lastError = msg.message; console.error("TapeBar: " + lastError); }
          render();
          if (msg.event === "saved" && typeof msg.path === "string")
            notifySaved({path:msg.path, ...details, hasSignal:msg.hasSignal !== false, recovered:false});
        } catch (error) { console.warn("TapeBar: invalid helper message " + line.slice(0,200)); }
      }
    };
    try {
      task = hs.task.create(helper, args, (code, reason, error) => {
        const finishedMode = currentMode; task = null; currentMode = null; phase = "Ready"; stopMonitor();
        if (silentFiles > 0) lastWarning = silentFiles === filesSaved
          ? "Saved, but no audio detected. " + sourceHint()
          : silentFiles + " silent file(s) saved.";
        if (filesSaved && mixSummary && (!mixSummary.speakerSeen || !mixSummary.micSeen)) {
          const side = !mixSummary.speakerSeen && !mixSummary.micSeen ? "both inputs" : !mixSummary.speakerSeen ? "playback" : "microphone";
          lastWarning = "Saved, but no " + side + " signal detected.";
        }
        const lost = [["playback",mixSummary?.speakerLost],["microphone",mixSummary?.micLost]].filter(([,s]) => s > 0)
          .map(([side,s]) => ({side, s, text:s.toFixed(1) + " s of " + side + " audio"}));
        if (lost.length) console.log("TapeBar: late audio lost: " + lost.map(x => x.side + " " + x.s.toFixed(3) + " s").join(", "));
        const missing = lost.filter(x => x.s >= 0.2).map(x => x.text);
        if (filesSaved && missing.length) lastWarning = [lastWarning,"Saved, but " + missing.join(" and ") + " arrived too late and is missing."].filter(Boolean).join(" ");
        if (encodingWarning) lastWarning = [encodingWarning,lastWarning].filter(Boolean).join(" ");
        // The helper handles ordinary termination itself, so a signal is always a crash.
        if (reason === "uncaughtSignal" && !lastError)
          lastError = "TapeBar's audio helper stopped unexpectedly" + (stopping ? " while finishing" : "") +
            ". Some audio may not have been saved. Open TapeBar and choose Recover interrupted recording.";
        else if (code !== 0 && !lastError)
          lastError = error || stderr.trim() || ("Audio helper exited (" + reason + ", " + code + "). Reinstall TapeBar if this continues.");
        if (menuBar) {
          if (lastError) alert(lastError);
          else if (lastWarning) alert(lastWarning);
          else if (lastFile) alert("Saved " + basename(lastFile));
          else alert(finishedMode === "sound" ? "No audio crossed the threshold." : "No audio was saved. Check the selected source and permissions.");
        }
        render(); refreshRecoveries(true);
      }, null, receive);
      task.start();
      // The task may report failure synchronously on an older Hammerspoon build.
      if (task) {
        try { monitorTimer = hs.timer.doEvery(1, updateMonitor); }
        catch (e) { console.warn("TapeBar: audio monitor timer unavailable: " + e.message); }
      }
    } catch (error) {
      task = null; phase = "Ready"; currentMode = null; stopMonitor();
      lastError = String(error.message || error); alert(lastError); render(); return false;
    }
    return true;
  }

  function cancelSchedule() {
    if (scheduleTimer) scheduleTimer.stop();
    scheduleTimer = null; schedule = null; phase = "Ready"; render();
  }

  function stopRecording() {
    if (schedule) { cancelSchedule(); return; }
    if (!task || phase === "Finishing…") return;
    stopping = true; phase = "Finishing…"; render();
    try { task.sendInput("stop\n"); task.closeInput(); } catch (e) { console.error(e); }
  }

  function armSchedule(date) {
    if (active()) return;
    const target = date.getTime();
    if (!Number.isFinite(target) || target <= Date.now()) { alert("Choose a time in the future."); return; }
    if (usesApp()) {
      // Settle now which copy is meant. The application may also be opened later.
      if (followApplication() === null && selectedApps().length) { alert(applicationProblem()); return; }
    }
    schedule = date; phase = "Scheduled"; render();
    let followedAt = Date.now();
    scheduleTimer = hs.timer.doEvery(1, () => {
      if (Date.now() < target) {
        if (usesApp() && Date.now() - followedAt >= 5000) { followedAt = Date.now(); followApplication(); }
        return;
      }
      // Never unexpectedly record an event missed by more than a minute (e.g. asleep).
      const missed = Date.now() - target > 60_000;
      cancelSchedule();
      if (missed) alert("Scheduled start missed while the Mac was asleep or unavailable.");
      else launchRecording("schedule");
    });
  }

  function promptSchedule() {
    if (active() || permissionDialogOpen || !menuBar) return false;
    return withPermissionGuide(showSchedulePrompt);
  }

  function showSchedulePrompt() {
    const date = new Date(Date.now() + 5 * 60_000);
    const pad = n => String(n).padStart(2,"0");
    const local = date.getFullYear() + "-" + pad(date.getMonth()+1) + "-" + pad(date.getDate()) + " " + pad(date.getHours()) + ":" + pad(date.getMinutes());
    hs.ui.textPrompt("Schedule recording")
      .informativeText("Enter a local date and time (YYYY-MM-DD HH:MM). The Mac must be awake and permissions already granted.")
      .defaultText(local).buttons(["Schedule","Cancel"]).onButton((idx,text) => {
        if (idx !== 0 || !menuBar || active()) return;
        const m = /^(\d{4})-(\d{2})-(\d{2}) (\d{2}):(\d{2})$/.exec(text.trim());
        if (!m) { alert("Use YYYY-MM-DD HH:MM."); return; }
        const n = m.slice(1).map(Number);
        const d = new Date(n[0],n[1]-1,n[2],n[3],n[4]);
        if (d.getFullYear() !== n[0] || d.getMonth() !== n[1]-1 || d.getDate() !== n[2] ||
            d.getHours() !== n[3] || d.getMinutes() !== n[4]) { alert("Invalid date or time."); return; }
        armSchedule(d);
      }).show();
    return true;
  }
  function chooseDirectory() {
    hs.ui.filePicker().message("Choose where to save TapeBar recordings")
      .canChooseFiles(false).canChooseDirectories(true).allowsMultipleSelection(false)
      .defaultPath(settings.directory).onSelection(p => { if (typeof p === "string") set("directory", p); }).show();
  }

  function promptFilename() {
    if (active()) return;
    hs.ui.textPrompt("Recording filename template")
      .informativeText("Example: Call_{app}_%Y-%m-%d_%H-%M-%S. File extension is automatic.")
      .defaultText(settings.filenameTemplate).buttons(["Save","Cancel"])
      .onButton((index,text) => {
        if (index !== 0 || !menuBar || active()) return;
        const template = String(text).trim();
        if (!validTemplate(template) || !previewName(template,settings)) { alert("Invalid template. Check the variable list and avoid path separators."); return; }
        set("filenameTemplate",template);
      }).show();
  }

  function showTemplateHelp() {
    hs.ui.dialog("Filename variables")
      .informativeText("{date}, {time}, {source}, {app}, {mode}, {counter}, {id}, {format}. Date codes: %Y %m %d %H %M %S. More in README.")
      .buttons(["OK"]).show();
  }

  function togglePause() {
    if (task && currentMode === "manual" && ["Recording","Paused"].includes(phase))
      task.sendInput(phase === "Paused" ? "resume\n" : "pause\n");
  }

  function destroyShortcuts() {
    for (const hk of shortcuts) {
      try {
        if (typeof hk.destroy === "function") hk.destroy();
        else if (typeof hk.delete === "function") hk.delete();
        else hk.disable();
      } catch (_) {}
    }
    shortcuts = [];
  }

  function enableShortcuts() {
    if (shortcuts.length) return true;
    const mods = ["ctrl","alt","cmd"];
    const bindings = [
      ["r", () => {
        if (task) stopRecording();
        else if (schedule) alert("A recording is scheduled. Cancel it from the menu first.");
        else startRecording("manual");
      }],
      ["p", togglePause]
    ];
    try {
      // Avoid overriding macOS shortcuts or other already-enabled Hammerspoon shortcuts.
      const existing = typeof hs.hotkey.getHotkeys === "function" ? hs.hotkey.getHotkeys() : [];
      const normalize = list => list.map(m => ({control:"ctrl",option:"alt",command:"cmd"}[m] || m)).sort().join(",");
      const codes = typeof hs.hotkey.getKeyCodeMap === "function" ? hs.hotkey.getKeyCodeMap() : {};
      for (const [key,fn] of bindings) {
        if (existing.some(h => normalize(h.mods || []) === normalize(mods) &&
            (String(h.key).toLowerCase() === key || (codes[key] !== undefined && h.keyCode === codes[key]))))
          throw new Error("Shortcut already used: Ctrl+Option+Cmd+" + key.toUpperCase());
        if (typeof hs.hotkey.assignable === "function" && !hs.hotkey.assignable(mods,key))
          throw new Error("Shortcut unavailable: Ctrl+Option+Cmd+" + key.toUpperCase());
        const hk = hs.hotkey.bind(mods,key,fn);
        if (!hk) throw new Error("Could not bind Ctrl+Option+Cmd+" + key.toUpperCase());
        shortcuts.push(hk);
      }
      return true;
    } catch (e) {
      destroyShortcuts();
      alert("Shortcuts not enabled: " + e.message);
      return false;
    }
  }

  function toggleShortcuts() {
    if (active()) return;
    if (shortcuts.length) { destroyShortcuts(); set("hotkeys",false); }
    else if (enableShortcuts()) set("hotkeys",true);
  }

  const toggleOption = (title, key, value) => ({title, checked: settings[key] === value, fn: () => set(key,value)});
  const submenu = (title, menu) => ({title, menu, disabled: active()});

  function openFolder() {
    // Use Hammerspoon filesystem operations for tilde expansion, not a shell command.
    // The helper will create this directory on the first recording. For the default
    // directory, derive the home location from the standard macOS process environment.
    const path = settings.directory;
    const args = [path];
    if (path.startsWith("~/")) {
      hs.task.runAsync("/usr/bin/printenv", ["HOME"]).then(r => {
        const full = r.stdout.trim() + path.slice(1);
        return hs.task.runAsync("/bin/mkdir", ["-p", full]).then(() => hs.task.runAsync("/usr/bin/open",[full]));
      }).catch(e => alert("Could not open recording folder: " + e.message));
    } else {
      hs.task.runAsync("/bin/mkdir",["-p",args[0]]).then(() => hs.task.runAsync("/usr/bin/open",args))
        .catch(e => alert("Could not open recording folder: " + e.message));
    }
  }

  function buildMenu() {
    const busy = active();
    if (!busy) { refreshMicrophones(); refreshRecoveries(); }
    const sourceName = usesApp() ? (settings.appName || "Application") + (mixed() ? " + mic" : "")
      : settings.source === "mic" ? "Microphone" : settings.source === "system-mic" ? "System audio + mic" : "System audio";
    const result = [info("TapeBar v" + VERSION)];
    if (schedule) result.push(info("Starts " + schedule.toLocaleString()), item("Cancel scheduled recording",stopRecording));
    else if (recovering) result.push(info("Recovering recording…"));
    else if (task) {
      const recent = db !== null && Date.now() - packetTime <= 5000;
      result.push(info("Recorded " + fmtTime(seconds)));
      if (checkpointSeconds !== null) result.push(info("Current file checkpointed: " + fmtTime(checkpointSeconds)));
      if (diskWarning) result.push(info("Low disk space"));

      if (usesMicrophone() && actualMicrophone) result.push(info("Input device: " + actualMicrophone.name + (actualMicrophone.isDefault ? " (system default at start)" : "")));
      if (waitingForApp) result.push(info("Waiting for " + (settings.appName || "the application") + " to play audio"));
      result.push(info(recent ? meterBar(db) + "  " + Math.round(db) + " dBFS" : "Awaiting audio"));
      if (mixed()) {
        const fresh = mix && Date.now()-mixTime < 5000;
        result.push(info(fresh && mix.speakerRecent ? "Playback  " + meterBar(mix.speakerDB) + " " + Math.round(mix.speakerDB) + " dBFS" : "Playback: awaiting audio"));
        result.push(info(fresh && mix.micRecent ? "Mic         " + meterBar(mix.micDB) + " " + Math.round(mix.micDB) + " dBFS" : "Mic: awaiting audio"));
        const silent = silentInputs();
        if (silent) result.push(info(silent.playback && silent.microphone ? "Neither input has a signal yet" : silent.playback ? "No playback signal yet" : "No microphone signal yet"));
      }
      const issue = captureIssue();
      if (issue) {
        result.push(info(issue));
        if (settings.source !== "mic") result.push(item("Check audio permissions…", () => showPermissionGuide()));
      }
      if (currentMode === "manual" && ["Recording","Paused"].includes(phase)) {
        result.push(item(phase === "Paused" ? "Resume" : "Pause", togglePause));
      }
      result.push({title:"Stop recording", fn:stopRecording, disabled:phase === "Finishing…"});
    } else {
      result.push(item("Start recording", () => startRecording("manual")),
        item("Record when sound is detected", () => startRecording("sound")), item("Schedule recording…", promptSchedule));
    }
    result.push(divider);
    const selectedPID = resolvePID();
    const appMenu = (kind) => applications().map(a => ({
      title: a.name, checked: settings.source === kind && a.pid === selectedPID,
      fn: () => {
        if (active()) return;
        temporaryAppPID = a.pid;
        settings.appBundle = a.bundleID || null; settings.appName = a.name;
        set("source",kind);
        resolvePID(); // remember which other copies were not picked
      }
    }));
    const appsOnly=appMenu("app"), appsWithMic=appMenu("app-mic");
    result.push(submenu("Source: " + sourceName, [
      toggleOption("System audio","source","system"), toggleOption("Microphone","source","mic"),
      {title:"Application",menu:appsOnly.length ? appsOnly : [info("No applications found")]},
      divider, toggleOption("System audio + microphone","source","system-mic"),
      {title:"Application + microphone",menu:appsWithMic.length ? appsWithMic : [info("No applications found")]}
    ]), microphoneMenu(), submenu("Format: " + settings.format.toUpperCase(), [
      toggleOption("M4A (Small files, everyday use)","format","m4a"), toggleOption("WAV (Lossless, for editing)","format","wav"),
      divider, {title:"M4A bitrate: " + settings.bitrate + " kbps", menu:
        bitrates.map(([kbps,use]) => toggleOption(kbps + " kbps (" + use + ")","bitrate",kbps))}
    ]), submenu("Sound detection", [
      {title:"Threshold: " + settings.threshold + " dBFS",menu:[-60,-50,-40,-35,-30,-25,-20,-15].map(n => toggleOption(n+" dBFS","threshold",n))},
      {title:"Quiet for " + settings.quiet + " s",menu:[1,2,3,5,10,30,60].map(n=>toggleOption(n+" seconds","quiet",n))},
      divider, toggleOption("Finish file after silence","silence","split"), toggleOption("Pause same file during silence","silence","pause")
    ]), submenu("Time limit: " + (settings.duration ? settings.duration+" min" : "None"), [
      toggleOption("No limit","duration",0), ...[1,5,10,15,30,60,120].map(n=>toggleOption(n+" minutes","duration",n))
    ]));
    if (mixed()) {
      // Separate sides are not summed, so they are recorded at their own level.
      const separate = settings.layout === "separate";
      const level = (name, key) => ({title:name + " level: " + Math.round(settings[key]*100) + "%", disabled:separate,
        menu:[0.25,0.5,0.75,1].map(n=>toggleOption(Math.round(n*100)+"%",key,n))});
      result.push(submenu("Channels: " + (separate ? "Mic left, playback right" : "Mixed"), [
        toggleOption("Mixed (Both sides in both ears)","layout","mixed"),
        toggleOption("Mic left, playback right (For editing or transcripts)","layout","separate"),
        divider, level("Playback","speakerGain"), level("Microphone","micGain"),
        ...(!separate && settings.speakerGain + settings.micGain > 1 ? [info("Above 100% together, loud sound may clip")] : [])
      ]));
    }
    result.push({title:"Choose output folder…",fn:chooseDirectory,disabled:busy},
      item("Open recordings folder",openFolder), recoveryMenu(),divider,
      submenu("Preferences", [
        {title:"Filename template…",fn:promptFilename},
        info("Example: " + previewName(settings.filenameTemplate,settings).slice(0,90) + "." + settings.format),
        item("Filename variables…",showTemplateHelp),
        {title:"Enable global shortcuts",checked:shortcuts.length === 2,fn:toggleShortcuts},
        info("⌃⌥⌘R  Start / stop recording"),info("⌃⌥⌘P  Pause / resume"),
      ]),
      item("Audio permissions…", () => showPermissionGuide()));
    if (lastFile) result.push(item("Reveal last recording",() => hs.task.runAsync("/usr/bin/open",["-R",lastFile]).catch(e=>alert(e.message))));
    if (lastError || lastWarning) {
      result.push(divider);
      if (lastError) result.push(info("Last error: " + lastError.slice(0,150)));
      if (lastWarning) result.push(info("Warning: " + lastWarning.slice(0,150)));
      result.push(item("Clear status",()=>{lastError=null;lastWarning=null;render();}));
    }
    return result;
  }

  function stopController() {
    stopRecording();
    stopMonitor();
    recoveryGeneration++; recoveryLoading = false; recoveryScanAt = null;
    micListGeneration++; micListLoading = false; microphoneListAt = null; microphoneListError = null;
    microphones = []; defaultMicUID = null;
    destroyShortcuts();
    dialogGeneration++; permissionDialogOpen = false;
    try { permissionDialog?.close(); } catch (_) {}
    permissionDialog = null;
    if (menuBar) { menuBar.destroy(); menuBar = null; }
  }

  const controller = {
    // Called with each saved recording. Set it in hs.spoons.use()'s config.
    onSaved: null,
    start() {
      if (menuBar) return this;
      menuBar = hs.menubar.create(false,"TapeBar");
      displayedSymbol = undefined;
      menuBar.setMenu(buildMenu); render(); refreshMicrophones(); refreshRecoveries(true);
      if (settings.hotkeys && !enableShortcuts()) set("hotkeys",false);
      return this;
    },
    stop() {
      stopController();
      return this;
    },
    shutdown() { stopController(); },
    record() { return startRecording("manual"); },
    arm() { return startRecording("sound"); },
    stopRecording,
    status() { return {version:VERSION, phase, seconds, db, lastFile, lastError, lastWarning, signalSeen, mix, actualMicrophone, checkpointSeconds, diskWarning, recoveries:recoveries.length, recovering}; }
  };
  return controller;
}

module.exports = makeController();

const assert = require("node:assert/strict");
const fs = require("node:fs");
const vm = require("node:vm");
const path = require("node:path");
const version = require("../TapeBar.spoon2/spoon.json").version;
const source = fs.readFileSync(path.join(__dirname,"../TapeBar.spoon2/init.js"),"utf8");

function setup(options = {}) {
  const menus = [], tasks = [], alerts = [], timers = [], writes = [], reads = [], runs = [], hotkeys = [], dialogs = [], errors = [];
  let prompt, clock = new Date(2026, 11, 28, 12, 0, 0).getTime();
  class FakeDate extends Date {
    constructor(...args) { super(...(args.length ? args : [clock])); }
    static now() { return clock; }
  }
  let saved = options.saved === undefined ? {permissionGuideSeen:true} : options.saved;
  const hs = {
    appinfo: {configDir:"/test/config"},
    fs: {exists:p=>p.endsWith("/soundlatch-settings.json") ? options.legacy != null : saved != null, read:p=>{
      if (p === "/test/TapeBar.spoon2/spoon.json") return JSON.stringify({version});
      reads.push(p);
      const value=p.endsWith("/soundlatch-settings.json") ? options.legacy : saved;
      if (value == null) throw new Error("No such file or directory: " + p);
      return JSON.stringify(value);
    }, write:(...a)=>{
      writes.push(a); saved = JSON.parse(a[1]); return true;
    }},
    application: {runningApplications:()=>options.apps || [{name:"Test Player",kind:"standard",pid:42,bundleID:"test.player"}]},
    menubar: {create:()=>{
      const bar={title:"",setMenu(fn){this.menu=fn;},setTooltip(text){this.tooltip=text;},destroy(){this.destroyed=true;},setIcon(icon){this.icon=icon;}};
      menus.push(bar); return bar;
    }},
    ui: {
      alert(text){alerts.push(text); return {duration(){return this;},show(){}};},
      dialog(title) {
        const d={title,informativeText(t){this.text=t;return this;},buttons(b){this.labels=b;return this;},onButton(fn){this.click=fn;return this;},show(){this.shown=true;return this;},close(){this.closed=true;}};
        dialogs.push(d); return d;
      },
      textPrompt(title){return {informativeText(){return this;},defaultText(){return this;},buttons(){return this;},onButton(fn){prompt=fn;return this;},show(){}};}
    },
    timer:{doEvery(n,fn){const t={fn,stop(){this.stopped=true;}};timers.push(t);return t;}},
    hotkey:{
      getHotkeys:()=>options.existingHotkeys || [],
      assignable:(mods,key)=>!options.unavailableKeys?.includes(key),
      bind(mods,key,fn) {
        if (options.failBind === key) return null;
        const hk={key,mods,fn,destroy(){this.destroyed=true;}};
        hotkeys.push(hk);return hk;
      }
    },
    task:{
      create(executable,args,done,environment,output){
        const t={executable,args,done,output,inputs:[],start(){this.started=true;return this;},sendInput(v){this.inputs.push(v);},closeInput(){this.closed=true;}};
        tasks.push(t);return t;
      },
      runAsync:async (...args)=>{
        runs.push(args);
        if (args[1]?.[0] === "--list-recoveries") {
          const list = typeof options.recoveries === "function" ? options.recoveries() : options.recoveries || [];
          return {stdout:JSON.stringify({recoveries:list})};
        }
        if (args[1]?.[0] === "--discard") return {stdout:JSON.stringify(options.discard ? options.discard(args[1]) : {discarded:args[1][2]})};
        if (args[1]?.[0] === "--recover") {
          const result = typeof options.recover === "function" ? options.recover(args[1]) : options.recover || {path:"/tmp/recovered.wav"};
          return {stdout:JSON.stringify(result)};
        }
        if (args[1]?.[0] === "--list-microphones") {
          const list = typeof options.microphones === "function" ? options.microphones() :
            options.microphones || {devices:[{uid:"builtin:mic",name:"Built-in Microphone"},{uid:"shokz:bluetooth",name:"Shokz OpenComm"}],defaultUID:"builtin:mic"};
          if (list instanceof Error) throw list;
          return {stdout:JSON.stringify(list)};
        }
        return {stdout:"/Users/test\n"};
      }
    }
  };
  const context={hs,Date:FakeDate,console:{log(){},warn(){},error:(...a)=>errors.push(a.join(" "))},module:{exports:{}},__dirname:"/test/TapeBar.spoon2"};
  if (!options.noIcons) {
    context.HSImage={
      fromSymbol:name=>options.missingNativeTape && name==="recordingtape" ? null : {symbol:name},
      fromPath:p=>{
        if (options.missingCassette) return null;
        let template=false, size;
        // Mirrors HSImage.size replacing NSImage with a new non-template
        // image. A test would fail if the controller sets template first.
        return {path:p,
          get template(){return template;},
          set template(v){template=options.templateUnsupported ? false : v;},
          get size(){return size;},
          set size(v){size=v;template=false;}
        };
      }
    };
    context.HSSize=class {constructor(w,h){this.width=w;this.height=h;}};
    context.HSColor={hex:hex=>({hex})};
  }
  vm.runInNewContext(source,context);
  const app=context.module.exports;
  app.start();
  return {app, menus,tasks,alerts,timers,writes,reads,runs,hotkeys,dialogs,errors, prompt:()=>prompt,
    advance(ms){clock+=ms; for (const t of [...timers]) if(!t.stopped) t.fn();},
    setClock(ms){clock+=ms;}};
}
function event(task, message){task.output("stdout",JSON.stringify(message)+"\n");}
function find(menu, prefix){return menu.find(x=>x.title.startsWith(prefix));}
function arg(task,name){return task.args[task.args.indexOf(name)+1];}
let count=0;
function test(name,fn){fn();count++;console.log("PASS "+name);}

test("Manual recording, fragmented JSON, live meter, pause, resume and stop",()=>{
  const {app,tasks,menus,alerts,timers} = setup();
  assert.equal(menus[0].icon.path,"/test/TapeBar.spoon2/assets/cassette-template.png");
  assert.equal(menus[0].icon.template,true);
  assert.equal(menus[0].icon.size.width,20);
  assert.equal(menus[0].icon.size.height,15);
  assert.equal(menus[0].menu()[0].title,"TapeBar v" + version);
  assert.equal(app.status().version,version);
  assert.equal(app.record(),true);
  assert.equal(app.record(),false);
  assert.equal(tasks.length,1);
  assert.equal(arg(tasks[0],"--source"),"system");
  assert.equal(arg(tasks[0],"--template"),"TapeBar_{date}_{time}_{id}");
  assert.equal(arg(tasks[0],"--directory"),"~/Music/TapeBar");
  assert.equal(tasks[0].executable,"/test/TapeBar.spoon2/TapeBarHelper.app/Contents/MacOS/TapeBar");
  event(tasks[0],{event:"state",state:"Recording"});
  tasks[0].output("stdout",'{"event":"meter","db":');
  tasks[0].output("stdout",'-22,"seconds":65,"signalSeen":true}\n');
  assert.equal(menus[0].icon.symbol,"record.circle.fill");
  assert.equal(menus[0].menu()[0].title,"TapeBar v" + version);
  assert.equal(menus[0].titleColor.hex,"#FF453A");
  assert.match(menus[0].title,/01:05/);
  assert.ok(menus[0].menu().some(row=>row.title.includes("-22 dBFS")));
  find(menus[0].menu(),"Pause").fn();
  assert.equal(tasks[0].inputs[0],"pause\n");
  event(tasks[0],{event:"state",state:"Paused"});
  assert.equal(menus[0].icon.symbol,"pause.circle");
  find(menus[0].menu(),"Resume").fn();
  assert.equal(tasks[0].inputs[1],"resume\n");
  app.stopRecording();
  assert.equal(tasks[0].inputs[2],"stop\n");
  assert.equal(tasks[0].closed,true);
  assert.equal(app.status().phase,"Finishing…");
  event(tasks[0],{event:"state",state:"Recording"});
  assert.equal(app.status().phase,"Finishing…");
  event(tasks[0],{event:"saved",path:"/tmp/example.wav",hasSignal:true});
  tasks[0].done(0,"exit");
  assert.equal(app.status().phase,"Ready");
  assert.equal(app.status().lastFile,"/tmp/example.wav");
  assert.equal(app.status().lastWarning,null);
  assert.match(alerts.at(-1),/Saved example.wav/);
  assert.ok(timers[0].stopped);
});

test("Per-app sound recording receives selected PID; helper failure is surfaced",()=>{
  const {app,tasks,menus,writes} = setup();
  find(find(menus[0].menu(),"Source:").menu,"Application").menu[0].fn();
  assert.equal(writes.length,1);
  app.arm();
  assert.equal(arg(tasks[0],"--pid"),"42");
  assert.equal(arg(tasks[0],"--mode"),"sound");
  event(tasks[0],{event:"state",state:"Listening for sound"});
  assert.equal(menus[0].icon.symbol,"ear");
  event(tasks[0],{event:"error",message:"Permission denied"});
  tasks[0].done(1,"exit");
  assert.equal(app.status().lastError,"Permission denied");
});

test("The picked copy of an application is recorded; an ambiguous one is not guessed",()=>{
  const copy=pid=>({name:"Browser",kind:"standard",pid,bundleID:"test.browser"});
  const options={apps:[copy(42),copy(43)]};
  const {app,tasks,menus,alerts}=setup(options);
  const copies=()=>find(find(menus[0].menu(),"Source:").menu,"Application").menu;
  copies()[1].fn();
  assert.deepEqual(Array.from(copies(),x=>x.checked),[false,true]);
  app.record();
  assert.equal(arg(tasks[0],"--pid"),"43");
  tasks[0].done(0,"exit","");
  options.apps=[copy(42),copy(44)]; // the picked copy quit
  assert.equal(app.record(),false);
  assert.match(alerts.at(-1),/Several copies of Browser/);
  options.apps=[copy(44)]; // restarted, and now unambiguous
  app.record();
  assert.equal(arg(tasks[1],"--pid"),"44");
});

test("Another copy is never recorded after the picked one quits, now or on a schedule",()=>{
  const copy=pid=>({name:"Browser",kind:"standard",pid,bundleID:"test.browser"});
  for (const kind of ["Application","Application + microphone"]) for (const scheduled of [false,true]) {
    const options={apps:[copy(42),copy(43)]};
    const x=setup(options);
    find(x.menus[0].menu(),"Source:").menu.find(i=>i.title===kind).menu[1].fn();
    const start=()=>{
      if (!scheduled) return x.app.record();
      find(x.menus[0].menu(),"Schedule recording").fn();
      x.prompt()(0,"2026-12-28 12:01");
      assert.equal(x.app.status().phase,"Scheduled");
    };
    if (scheduled) start();
    options.apps=[copy(42)];
    if (scheduled) x.advance(60_000); else start();
    assert.equal(x.tasks.length,0);
    assert.match(x.alerts.at(-1),/selected copy of Browser has quit/);
    if (scheduled) assert.match(x.app.status().lastError,/did not start/);
  }
});

test("A schedule follows a restarted application, but is refused while the copy is ambiguous",()=>{
  const copy=pid=>({name:"Browser",kind:"standard",pid,bundleID:"test.browser"});
  const saved={permissionGuideSeen:true,source:"app",appBundle:"test.browser",appName:"Browser"};
  const schedule=x=>{ find(x.menus[0].menu(),"Schedule recording").fn(); x.prompt()(0,"2026-12-28 12:01"); };
  const options={saved,apps:[copy(42)]}, x=setup(options);
  schedule(x);
  options.apps=[copy(50)];
  x.advance(60_000);
  assert.equal(arg(x.tasks[0],"--pid"),"50");
  const y=setup({saved,apps:[copy(42),copy(43)]});
  schedule(y);
  assert.equal(y.app.status().phase,"Ready");
  assert.match(y.alerts.at(-1),/Several copies/);
});

test("A copy opened while a schedule waits is not taken for a restart",()=>{
  const copy=pid=>({name:"Browser",kind:"standard",pid,bundleID:"test.browser"});
  const saved={permissionGuideSeen:true,source:"app",appBundle:"test.browser",appName:"Browser"};
  const run=steps=>{
    const options={saved,apps:[copy(42)]}, x=setup(options);
    find(x.menus[0].menu(),"Schedule recording").fn();
    x.prompt()(0,"2026-12-28 12:01");
    for (const pids of steps) { options.apps=pids.map(copy); x.advance(10_000); }
    x.advance(60_000-steps.length*10_000);
    return x;
  };
  const other=run([[42,43],[43]]);
  assert.equal(other.tasks.length,0);
  assert.match(other.app.status().lastError,/did not start.*has quit/);
  // A restarted copy is followed, and then protected in the same way.
  assert.equal(arg(run([[],[50],[50,51]]).tasks[0],"--pid"),"50");
  assert.equal(run([[],[50],[50,51],[51]]).tasks.length,0);
});

test("A helper crash while finishing is an error that points to recovery",()=>{
  for (const savedFirst of [false,true]) {
    const {app,tasks,alerts}=setup();
    app.arm();
    if (savedFirst) event(tasks[0],{event:"saved",path:"/tmp/First.m4a",hasSignal:true});
    app.stopRecording();
    tasks[0].done(11,"uncaughtSignal","");
    assert.match(alerts.at(-1),/while finishing.*Recover interrupted recording/);
    assert.match(app.status().lastError,/unexpectedly/);
  }
});

test("Schedule and cancellation",()=>{
  const {app,menus,timers,tasks,prompt}=setup();
  find(menus[0].menu(),"Schedule recording").fn();
  prompt()(0,"2099-04-05 09:30");
  assert.equal(app.status().phase,"Scheduled");
  assert.equal(menus[0].icon.symbol,"clock");
  assert.equal(timers.length,1);
  assert.equal(app.record(),false);
  find(menus[0].menu(),"Cancel scheduled recording").fn();
  assert.equal(app.status().phase,"Ready");
  assert.equal(timers[0].stopped,true);
  assert.equal(tasks.length,0);
});

test("Levels that can clip are pointed out, only when mixed",()=>{
  const channels=saved=>find(setup({saved:{permissionGuideSeen:true,source:"system-mic",...saved}}).menus[0].menu(),"Channels:").menu;
  const noted=saved=>channels(saved).some(item=>item.title.includes("may clip"));
  assert.equal(noted({}),false);
  assert.equal(noted({speakerGain:0.25,micGain:0.75}),false);
  assert.equal(noted({speakerGain:0.75,micGain:0.5}),true);
  assert.equal(noted({speakerGain:1,micGain:1}),true);
  assert.equal(noted({speakerGain:1,micGain:1,layout:"separate"}),false);
});

test("Scheduled start with configured limit; no permission dialog at trigger",()=>{
  const x=setup();
  find(find(x.menus[0].menu(),"Time limit:").menu,"1 minutes").fn();
  find(x.menus[0].menu(),"Schedule recording").fn();
  x.prompt()(0,"2026-12-28 12:01");
  x.advance(60_000);
  assert.equal(x.tasks.length,1);
  assert.equal(arg(x.tasks[0],"--duration"),"1");
  assert.equal(arg(x.tasks[0],"--mode"),"schedule");
  assert.equal(x.dialogs.length,0);
  x.tasks[0].done(0,"exit");
  assert.equal(x.app.status().phase,"Ready");
});

test("Past/missed schedule does not start late",()=>{
  const x=setup();
  find(x.menus[0].menu(),"Schedule recording").fn();
  x.prompt()(0,"2026-12-28 12:01");
  x.advance(125_000);
  assert.equal(x.tasks.length,0);
  assert.match(x.alerts.at(-1),/missed/);
});

test("Fresh setup explains permissions; opening settings starts no capture; continuing remembers guidance",()=>{
  const x=setup({saved:null});
  assert.equal(x.app.record(),true);
  assert.equal(x.tasks.length,0);
  assert.equal(x.dialogs.length,1);
  assert.equal(x.app.record(),false);
  x.dialogs[0].click(1);
  assert.equal(x.tasks.length,0);
  assert.ok(x.runs.some(r=>/Privacy_ScreenCapture/.test(r[1]?.[0] || "")));
  assert.equal(x.writes.length,0);
  x.app.arm();
  x.dialogs[1].click(0);
  assert.equal(x.tasks.length,1);
  assert.equal(arg(x.tasks[0],"--mode"),"sound");
  assert.equal(JSON.parse(x.writes.at(-1)[1]).permissionGuideSeen,true);
});

test("Microphone bypasses system audio guide and keeps native permission handling",()=>{
  const x=setup({saved:{source:"mic",format:"m4a"}});
  x.app.record();
  assert.equal(x.dialogs.length,0);
  assert.equal(arg(x.tasks[0],"--source"),"mic");
  assert.equal(arg(x.tasks[0],"--format"),"m4a");
});

test("Manual silent recording warns once after grace, preserves the saved file, reports silent result",()=>{
  const x=setup();
  x.app.record();
  event(x.tasks[0],{event:"state",state:"Recording"});
  x.setClock(7900);
  event(x.tasks[0],{event:"meter",db:-120,seconds:7.9,signalSeen:false});
  x.advance(0);
  assert.equal(x.alerts.length,0);
  x.advance(100);
  assert.equal(x.alerts.length,1);
  assert.match(x.alerts[0],/No audio signal/);
  x.advance(1000);
  assert.equal(x.alerts.length,1);
  event(x.tasks[0],{event:"saved",path:"/tmp/silent.wav",hasSignal:false});
  x.tasks[0].done(0,"exit");
  assert.equal(x.app.status().lastFile,"/tmp/silent.wav");
  assert.match(x.app.status().lastWarning,/no audio detected/i);
  assert.equal(x.menus[0].icon.symbol,"exclamationmark.triangle");
  find(x.menus[0].menu(),"Clear status").fn();
  assert.equal(x.app.status().lastWarning,null);
});

test("Short silent file also warns even before live grace elapses",()=>{
  const x=setup();
  x.app.record();
  event(x.tasks[0],{event:"saved",path:"/tmp/quick.wav",hasSignal:false});
  x.app.stopRecording();
  x.tasks[0].done(0,"exit");
  assert.match(x.alerts.at(-1),/no audio detected/i);
});

test("A sound-armed quiet input is normal; no popup, but menu shows no signal",()=>{
  const x=setup();
  x.app.arm();
  event(x.tasks[0],{event:"state",state:"Listening for sound"});
  x.setClock(9000);
  event(x.tasks[0],{event:"meter",db:-120,seconds:0,signalSeen:false});
  x.advance(0);
  assert.equal(x.alerts.length,0);
  assert.ok(x.menus[0].menu().some(row=>row.title==="No audio signal detected yet"));
  event(x.tasks[0],{event:"meter",db:-28,seconds:0.3,signalSeen:true});
  assert.ok(!x.menus[0].menu().some(row=>row.title==="No audio signal detected yet"));
  assert.equal(x.app.status().signalSeen,true);
});

test("Historically audible recording does not warn during later silence; stale callbacks do warn",()=>{
  const x=setup();
  x.app.record();
  event(x.tasks[0],{event:"state",state:"Recording"});
  event(x.tasks[0],{event:"meter",db:-21,seconds:1,signalSeen:true});
  x.setClock(9000);
  event(x.tasks[0],{event:"meter",db:-120,seconds:9,signalSeen:true});
  x.advance(0);
  assert.equal(x.alerts.length,0);
  x.advance(5100);
  assert.match(x.alerts[0],/No recent audio buffers/);
});

test("No audio callbacks produces diagnostic; manual pause does not",()=>{
  const x=setup();
  x.app.record();
  event(x.tasks[0],{event:"state",state:"Recording"});
  event(x.tasks[0],{event:"state",state:"Paused"});
  x.advance(10000);
  assert.equal(x.alerts.length,0);
  event(x.tasks[0],{event:"state",state:"Recording"});
  x.advance(1000);
  assert.match(x.alerts[0],/No recent audio buffers/);
});

test("Old filename prefix migrates; templates validate and pass as structured arguments",()=>{
  const x=setup({saved:{permissionGuideSeen:true,threshold:-40,format:"m4a",filenamePrefix:"Meeting Notes"}});
  const preferences=()=>find(x.menus[0].menu(),"Preferences").menu;
  assert.ok(preferences().some(row=>row.title.startsWith("Example: Meeting Notes_")));
  const choose=()=>find(preferences(),"Filename template…").fn();
  choose(); x.prompt()(0,"../bad");
  assert.equal(x.writes.length,0);
  assert.match(x.alerts[0],/Invalid template/);
  choose(); x.prompt()(0,"{unknown}");
  assert.equal(x.writes.length,0);
  choose(); x.prompt()(0,"Call_{app}_%Y-%m-%d_%H-%M-%S_{counter}");
  assert.equal(JSON.parse(x.writes.at(-1)[1]).filenameTemplate,"Call_{app}_%Y-%m-%d_%H-%M-%S_{counter}");
  x.app.record();
  assert.equal(arg(x.tasks[0],"--template"),"Call_{app}_%Y-%m-%d_%H-%M-%S_{counter}");
  assert.equal(arg(x.tasks[0],"--threshold"),"-40");
  assert.equal(arg(x.tasks[0],"--format"),"m4a");
});

test("Bitrate names its use, encoding status, and successful saved result",()=>{
  const x=setup({saved:null});
  const format=()=>find(x.menus[0].menu(),"Format:");
  assert.equal(format().title,"Format: M4A"); // default for new users
  const rates=()=>find(format().menu,"M4A bitrate:");
  assert.equal(rates().title,"M4A bitrate: 96 kbps");
  assert.deepEqual(Array.from(rates().menu,r=>r.title),["64 kbps (Speech, voice notes)","96 kbps (Calls, videos, everyday use)","128 kbps (Music)","192 kbps (High-quality music)"]);
  assert.deepEqual(Array.from(rates().menu,r=>r.checked),[false,true,false,false]);
  find(rates().menu,"128 kbps").fn();
  assert.equal(rates().title,"M4A bitrate: 128 kbps");
  x.app.record(); x.dialogs[0].click(0);
  assert.equal(arg(x.tasks[0],"--format"),"m4a");
  assert.equal(arg(x.tasks[0],"--bitrate"),"128");
  event(x.tasks[0],{event:"state",state:"Recording"});
  x.app.stopRecording();
  event(x.tasks[0],{event:"encoding"});
  assert.equal(x.app.status().phase,"Finishing…");
  event(x.tasks[0],{event:"saved",path:"/tmp/Call.m4a",hasSignal:true});
  x.tasks[0].done(0,"exit");
  assert.equal(x.app.status().lastFile,"/tmp/Call.m4a");
  assert.equal(x.app.status().lastWarning,null);
});

test("Settings from versions with MP3 and automatic bitrate move to M4A at 96 kbps",()=>{
  const x=setup({saved:{permissionGuideSeen:true,format:"mp3",bitrate:0}});
  x.app.record();
  assert.equal(arg(x.tasks[0],"--format"),"m4a");
  assert.equal(arg(x.tasks[0],"--bitrate"),"96");
  const y=setup({saved:{permissionGuideSeen:true,format:"wav",bitrate:64}});
  y.app.record();
  assert.equal(arg(y.tasks[0],"--format"),"wav");
  assert.equal(arg(y.tasks[0],"--bitrate"),"64");
});

test("M4A failure keeps and reports the WAV",()=>{
  const x=setup();
  x.app.record();
  event(x.tasks[0],{event:"warning",message:"M4A encoding failed; a WAV recording was saved instead."});
  event(x.tasks[0],{event:"saved",path:"/tmp/recovery.wav",hasSignal:true});
  x.tasks[0].done(0,"exit");
  assert.equal(x.app.status().lastFile,"/tmp/recovery.wav");
  assert.match(x.app.status().lastWarning,/WAV recording was saved/);
});
test("Audio that arrived too late is reported once saved, but not a trace of it",()=>{
  const run=(speakerLost,micLost)=>{
    const x=setup();
    x.app.record();
    event(x.tasks[0],{event:"saved",path:"/tmp/Call.m4a",hasSignal:true});
    event(x.tasks[0],{event:"mixSummary",speakerSeen:true,micSeen:true,speakerLost,micLost});
    x.tasks[0].done(0,"exit");
    return x.app.status().lastWarning;
  };
  assert.match(run(0,1.24),/^Saved, but 1\.2 s of microphone audio arrived too late/);
  assert.match(run(0.5,1),/0\.5 s of playback audio and 1\.0 s of microphone audio/);
  assert.ok(!run(0.05,0));
});
test("Every version number matches spoon.json",()=>{
  const read=p=>fs.readFileSync(path.join(__dirname,"..",p),"utf8");
  const version=JSON.parse(read("TapeBar.spoon2/spoon.json")).version;
  assert.equal(setup().app.status().version,version);
  // CI checks the committed helper separately, once GitHub has built the new one.
  for (const file of ["TapeBar.spoon2/init.js","Resources/Info.plist","Sources/TapeBar/main.swift"])
    assert.ok(!read(file).includes(version),file+" has its own copy of the version");
  assert.ok(read("README.md").includes("**Version "+version+"**"));
  assert.ok(read("CHANGELOG.md").includes("## "+version+"\n"));
});
test("Waiting for an application to play is shown, without a false warning",()=>{
  const saved={permissionGuideSeen:true,source:"app-mic",appBundle:"test.player",appName:"Test Player"};
  const x=setup({saved});
  const rows=()=>x.menus[0].menu().map(row=>row.title).join("\n");
  const meter=speakerSeen=>{
    event(x.tasks[0],{event:"meter",db:-20,seconds:1,signalSeen:true});
    event(x.tasks[0],{event:"mixMeter",speakerDB:-120,micDB:-20,speakerSeen,micSeen:true,speakerRecent:speakerSeen,micRecent:true});
  };
  x.app.record();
  event(x.tasks[0],{event:"playbackWaiting",waiting:true});
  event(x.tasks[0],{event:"state",state:"Recording"});
  assert.match(x.alerts.at(-1),/Test Player is not playing audio yet. Recording your microphone/);
  x.advance(60000); meter(false);
  assert.match(rows(),/Waiting for Test Player to play audio/);
  assert.doesNotMatch(rows(),/signal yet/);
  assert.doesNotMatch(x.menus[0].title,/!/);
  event(x.tasks[0],{event:"playbackWaiting",waiting:false});
  assert.doesNotMatch(rows(),/Waiting for|signal yet/);
  x.advance(9000); meter(false); // connected, but silent for too long
  assert.match(rows(),/No playback signal yet/);
  meter(true);
  assert.doesNotMatch(rows(),/signal yet/);
  // On its own the application delivers no buffers at all until it plays.
  const y=setup({saved:{...saved,source:"app"}});
  y.app.record();
  event(y.tasks[0],{event:"playbackWaiting",waiting:true});
  event(y.tasks[0],{event:"state",state:"Recording"});
  const before=y.alerts.length;
  y.advance(60000);
  assert.equal(y.alerts.length,before);
  event(y.tasks[0],{event:"playbackWaiting",waiting:false});
  y.advance(9000);
  assert.match(y.alerts.at(-1),/No recent audio buffers/);
});
test("onSaved gets each saved file once, with how it was recorded",()=>{
  const x=setup({saved:{permissionGuideSeen:true,source:"app-mic",appBundle:"test.player",appName:"Test Player",layout:"separate"}});
  const got=[];
  x.app.record(); // nothing is set yet, which is the normal case
  event(x.tasks[0],{event:"saved",path:"/tmp/0.m4a",hasSignal:true});
  x.tasks[0].done(0,"exit");
  x.app.onSaved=r=>got.push({...r});
  x.app.arm();
  event(x.tasks[1],{event:"encoding"});
  assert.equal(got.length,0);
  event(x.tasks[1],{event:"saved",path:"/tmp/1.m4a",hasSignal:true}); // a split; recording continues
  event(x.tasks[1],{event:"saved",path:"/tmp/2.m4a",hasSignal:false});
  x.tasks[1].done(0,"exit");
  const details={source:"app-mic",app:"Test Player",layout:"separate",recovered:false};
  assert.deepEqual(got,[{path:"/tmp/1.m4a",...details,hasSignal:true},{path:"/tmp/2.m4a",...details,hasSignal:false}]);
  find(find(x.menus[0].menu(),"Source:").menu,"Microphone").fn();
  x.app.record();
  event(x.tasks[2],{event:"saved",path:"/tmp/3.m4a",hasSignal:true});
  assert.deepEqual(got[2],{path:"/tmp/3.m4a",source:"mic",app:null,layout:null,hasSignal:true,recovered:false});
});
test("Separate channels are offered for mixed sources only, remembered and sent to the helper",()=>{
  const x=setup();
  const menu=()=>x.menus[0].menu();
  assert.ok(!menu().some(item=>item.title.startsWith("Channels:")));
  x.app.record();
  assert.ok(!x.tasks[0].args.includes("--layout"));
  x.tasks[0].done(0,"exit");
  find(find(menu(),"Source:").menu,"System audio + microphone").fn();
  assert.ok(find(menu(),"Channels: Mixed"));
  x.app.record();
  assert.equal(arg(x.tasks[1],"--layout"),"mixed");
  x.tasks[1].done(0,"exit");
  find(find(menu(),"Channels:").menu,"Mic left, playback right").fn();
  assert.ok(find(menu(),"Channels: Mic left, playback right"));
  const levels=()=>find(menu(),"Channels:").menu.filter(item=>item.title.includes(" level: "));
  assert.deepEqual([...levels().map(item=>item.disabled)],[true,true]); // nothing is summed
  find(find(menu(),"Channels:").menu,"Mixed").fn();
  assert.deepEqual([...levels().map(item=>item.disabled)],[false,false]);
  find(find(menu(),"Channels:").menu,"Mic left, playback right").fn();
  x.app.record();
  assert.equal(arg(x.tasks[2],"--layout"),"separate");
  const saved=JSON.parse(x.writes.at(-1)[1]);
  assert.equal(saved.layout,"separate");
  const y=setup({saved});
  y.app.record();
  assert.equal(arg(y.tasks[0],"--layout"),"separate");
  const z=setup({saved:{...saved,layout:"other"}});
  z.app.record();
  assert.equal(arg(z.tasks[0],"--layout"),"mixed");
});
test("Application plus microphone targets the selected browser and sends mix gain",()=>{
  const x=setup();
  const sources=()=>find(x.menus[0].menu(),"Source:").menu;
  find(sources(),"Application + microphone").menu[0].fn();
  const channels=find(x.menus[0].menu(),"Channels:").menu;
  find(find(channels,"Microphone level:").menu,"75%").fn();
  x.app.record();
  assert.equal(arg(x.tasks[0],"--source"),"app-mic");
  assert.equal(arg(x.tasks[0],"--pid"),"42");
  assert.equal(arg(x.tasks[0],"--speaker-gain"),"0.5");
  assert.equal(arg(x.tasks[0],"--mic-gain"),"0.75");
  event(x.tasks[0],{event:"state",state:"Recording"});
  event(x.tasks[0],{event:"mixMeter",speakerDB:-22,micDB:-15,speakerSeen:true,micSeen:true,speakerRecent:true,micRecent:true});
  assert.ok(x.menus[0].menu().some(item=>item.title.includes("Playback")&&item.title.includes("-22 dBFS")));
  assert.ok(x.menus[0].menu().some(item=>item.title.includes("Mic")&&item.title.includes("-15 dBFS")));
  event(x.tasks[0],{event:"mixSummary",speakerSeen:true,micSeen:true});
  event(x.tasks[0],{event:"saved",path:"/tmp/call.m4a",hasSignal:true});
  x.tasks[0].done(0,"exit");
  assert.equal(x.app.status().lastWarning,null);
});

test("System plus microphone warns if playback never had signal",()=>{
  const x=setup({saved:{permissionGuideSeen:true,source:"system-mic"}});
  x.app.record();
  assert.equal(arg(x.tasks[0],"--source"),"system-mic");
  assert.equal(x.tasks[0].args.includes("--pid"),false);
  event(x.tasks[0],{event:"state",state:"Recording"});
  x.setClock(9000);
  event(x.tasks[0],{event:"mixMeter",speakerDB:-120,micDB:-18,speakerSeen:false,micSeen:true,speakerRecent:true,micRecent:true});
  assert.ok(x.menus[0].menu().some(item=>item.title==="No playback signal yet"));
  event(x.tasks[0],{event:"mixSummary",speakerSeen:false,micSeen:true});
  event(x.tasks[0],{event:"saved",path:"/tmp/call.wav",hasSignal:true});
  x.tasks[0].done(0,"exit");
  assert.match(x.app.status().lastWarning,/no playback signal/);
});

test("Global shortcuts are opt-in and trigger and clean up correctly",()=>{
  const x=setup();
  assert.equal(x.hotkeys.length,0);
  find(find(x.menus[0].menu(),"Preferences").menu,"Enable global shortcuts").fn();
  assert.equal(x.hotkeys.length,2);
  x.hotkeys[0].fn();
  assert.equal(x.tasks.length,1);
  event(x.tasks[0],{event:"state",state:"Recording"});
  x.hotkeys[1].fn();
  assert.equal(x.tasks[0].inputs[0],"pause\n");
  x.hotkeys[0].fn();
  assert.equal(x.tasks[0].inputs[1],"stop\n");
  x.tasks[0].done(0,"exit");
  x.app.stop();
  assert.ok(x.hotkeys.every(h=>h.destroyed));
});

test("Shortcut binding conflict avoids changing other shortcuts and rolls back partial binding",()=>{
  const x=setup({failBind:"p"});
  find(find(x.menus[0].menu(),"Preferences").menu,"Enable global shortcuts").fn();
  assert.ok(x.hotkeys[0].destroyed);
  assert.match(x.alerts[0],/Shortcuts not enabled/);
  assert.equal(x.writes.length,0);
  const y=setup({existingHotkeys:[{key:"r",mods:["cmd","alt","ctrl"]}]});
  find(find(y.menus[0].menu(),"Preferences").menu,"Enable global shortcuts").fn();
  assert.equal(y.hotkeys.length,0);
  assert.match(y.alerts[0],/already used/);
});

test("Fallback icon functions without HSImage; first-run dialog cancelled when stopped",()=>{
  const x=setup({noIcons:true,saved:null});
  assert.equal(x.menus[0].title,"♪");
  x.app.record();
  x.app.stop();
  assert.ok(x.dialogs[0].closed);
  x.dialogs[0].click(0);
  assert.equal(x.tasks.length,0);
});

test("TapeBar starts clean, uses only its own settings, and leaves the old brand untouched",()=>{
  const x=setup({saved:null,legacy:{source:"mic",directory:"~/Music/SoundLatch",format:"mp3"}});
  assert.deepEqual(x.reads,[]);
  assert.equal(x.writes.length,0);
  x.app.record();
  assert.equal(x.dialogs.length,1);
  x.dialogs[0].click(0);
  assert.equal(x.tasks[0].executable,"/test/TapeBar.spoon2/TapeBarHelper.app/Contents/MacOS/TapeBar");
  assert.equal(arg(x.tasks[0],"--source"),"system");
  assert.equal(arg(x.tasks[0],"--directory"),"~/Music/TapeBar");
  assert.equal(arg(x.tasks[0],"--format"),"m4a");
  assert.equal(x.writes[0][0],"/test/config/tapebar-settings.json");
});
test("Existing TapeBar settings still load and preserve the chosen source and directory",()=>{
  const x=setup({saved:{permissionGuideSeen:true,source:"mic",format:"m4a",directory:"/test/recordings"}});
  assert.deepEqual(x.reads,["/test/config/tapebar-settings.json"]);
  assert.equal(x.app.record(),true);
  assert.equal(arg(x.tasks[0],"--source"),"mic");
  assert.equal(arg(x.tasks[0],"--format"),"m4a");
  assert.equal(arg(x.tasks[0],"--directory"),"/test/recordings");
});
test("Cassette template is applied after resizing; unsupported template falls back to native icons",()=>{
  const x=setup();
  assert.equal(x.menus[0].icon.template,true);
  assert.equal(x.menus[0].icon.size.width,20);
  const y=setup({templateUnsupported:true});
  assert.equal(y.menus[0].icon.symbol,"recordingtape");
  const z=setup({templateUnsupported:true,missingNativeTape:true});
  assert.equal(z.menus[0].icon.symbol,"waveform");
});
test("Missing cassette asset falls back to a system icon",()=>{
  const x=setup({missingCassette:true});
  assert.equal(x.menus[0].icon.symbol,"recordingtape");
});
const settle = () => new Promise(resolve => setImmediate(resolve));
async function asyncTest(name, fn) { await fn(); count++; console.log("PASS " + name); }
(async () => {
  await asyncTest("Lists microphones, marks default, persists selected device UID and reports opened input", async () => {
    const x=setup();
    await settle();
    const select=()=>find(x.menus[0].menu(),"Microphone:");
    assert.match(select().title,/System default \(Built-in Microphone\)/);
    assert.equal(find(select().menu,"System default").checked,true);
    find(select().menu,"Shokz OpenComm").fn();
    assert.match(select().title,/Shokz OpenComm/);
    assert.equal(find(select().menu,"Shokz OpenComm").checked,true);
    const saved=JSON.parse(x.writes.at(-1)[1]);
    assert.deepEqual(saved.microphone,{uid:"shokz:bluetooth",name:"Shokz OpenComm"});
    find(find(x.menus[0].menu(),"Source:").menu,"Microphone").fn();
    x.app.record();
    assert.equal(arg(x.tasks[0],"--microphone-uid"),"shokz:bluetooth");
    assert.equal(select().disabled,true);
    event(x.tasks[0],{event:"microphoneDevice",name:"Shokz OpenComm",uid:"shokz:bluetooth",isDefault:false});
    assert.ok(x.menus[0].menu().some(r=>r.title==="Input device: Shokz OpenComm"));
    event(x.tasks[0],{event:"saved",path:"/tmp/selected.wav",hasSignal:true});
    x.tasks[0].done(0,"exit");
    const restored=setup({saved:JSON.parse(x.writes.at(-1)[1])});
    await settle();
    assert.match(find(restored.menus[0].menu(),"Microphone:").title,/Shokz OpenComm/);
    restored.app.record();
    assert.equal(arg(restored.tasks[0],"--microphone-uid"),"shokz:bluetooth");
  });

  await asyncTest("Device UID applies to both mixed modes, not playback-only", async () => {
    const saved={permissionGuideSeen:true,source:"system-mic",microphone:{uid:"shokz:bluetooth",name:"Shokz OpenComm"}};
    const sys=setup({saved});
    await settle();
    sys.app.record();
    assert.equal(arg(sys.tasks[0],"--microphone-uid"),"shokz:bluetooth");
    const app=setup({saved:{...saved,source:"app-mic",appBundle:"test.player",appName:"Test Player"}});
    await settle();
    app.app.record();
    assert.equal(arg(app.tasks[0],"--microphone-uid"),"shokz:bluetooth");
    assert.equal(arg(app.tasks[0],"--pid"),"42");
    const playback=setup({saved:{...saved,source:"system"}});
    await settle();
    playback.app.record();
    assert.ok(!playback.tasks[0].args.includes("--microphone-uid"));
  });

  await asyncTest("Unavailable selection is retained; helper error surfaced without falling back", async () => {
    const saved={permissionGuideSeen:true,source:"mic",microphone:{uid:"missing",name:"Disconnected Headset"}};
    const x=setup({saved});
    await settle();
    const menu=find(x.menus[0].menu(),"Microphone:");
    assert.match(menu.title,/unavailable/);
    assert.equal(find(menu.menu,"Disconnected Headset").disabled,true);
    assert.equal(find(menu.menu,"System default").checked,false);
    x.app.record();
    assert.equal(arg(x.tasks[0],"--microphone-uid"),"missing");
    event(x.tasks[0],{event:"error",message:"Selected microphone is unavailable."});
    x.tasks[0].done(1,"exit");
    assert.match(x.app.status().lastError,/unavailable/);
    assert.equal(x.writes.length,0);
    find(find(x.menus[0].menu(),"Microphone:").menu,"System default").fn();
    assert.equal(JSON.parse(x.writes.at(-1)[1]).microphone,null);
    x.app.record();
    assert.ok(!x.tasks[1].args.includes("--microphone-uid"));
  });

  await asyncTest("Refresh removes disconnected devices and re-enables reconnected devices", async () => {
    const input={uid:"external:123",name:"USB Mic"};
    let devices=[input];
    const x=setup({saved:{permissionGuideSeen:true,source:"mic",microphone:input},microphones:()=>({devices,defaultUID:null})});
    await settle();
    const menu=()=>find(x.menus[0].menu(),"Microphone:");
    assert.equal(find(menu().menu,"USB Mic").checked,true);
    devices=[];
    find(menu().menu,"Refresh microphone list").fn();
    await settle();
    assert.match(menu().title,/unavailable/);
    devices=[input];
    x.setClock(6000);
    menu(); // opening menu automatically triggers refresh once the cache expires
    await settle();
    assert.doesNotMatch(menu().title,/unavailable/);
    assert.equal(find(menu().menu,"USB Mic").checked,true);
  });

  await asyncTest("Failed enumeration does not break default recording; no microphone permission dialog on enumeration", async () => {
    const x=setup({saved:{source:"mic"},microphones:new Error("cannot list microphones")});
    await settle();
    const menu=find(x.menus[0].menu(),"Microphone:");
    assert.ok(find(menu.menu,"Could not list microphones"));
    assert.equal(find(menu.menu,"System default").checked,true);
    assert.equal(x.dialogs.length,0);
    x.app.record();
    assert.ok(!x.tasks[0].args.includes("--microphone-uid"));
  });

  await asyncTest("Scheduled recording remembers explicit mic and displays disconnect failure with saved file", async () => {
    const x=setup({saved:{permissionGuideSeen:true,source:"system-mic",microphone:{uid:"usb-mic",name:"USB Mic"}}});
    await settle();
    find(x.menus[0].menu(),"Schedule recording").fn();
    x.prompt()(0,"2026-12-28 12:01");
    assert.equal(find(x.menus[0].menu(),"Microphone:").disabled,true);
    x.advance(60_000);
    assert.equal(arg(x.tasks[0],"--microphone-uid"),"usb-mic");
    event(x.tasks[0],{event:"error",message:"Selected microphone disconnected."});
    event(x.tasks[0],{event:"saved",path:"/tmp/partial.wav",hasSignal:true});
    x.tasks[0].done(1,"exit");
    assert.equal(x.app.status().lastFile,"/tmp/partial.wav");
    assert.match(x.app.status().lastError,/disconnected/);
  });

  await asyncTest("Checkpoint progress, pause and low-disk warning are surfaced without changing the recording state", async () => {
    const x=setup();
    await settle();
    x.app.record();
    event(x.tasks[0],{event:"state",state:"Recording"});
    event(x.tasks[0],{event:"fileOpened"});
    event(x.tasks[0],{event:"checkpoint",seconds:30.2});
    assert.equal(x.app.status().checkpointSeconds,30.2);
    assert.ok(find(x.menus[0].menu(),"Current file checkpointed: 00:30"));
    event(x.tasks[0],{event:"diskWarning",message:"Disk space is running low."});
    assert.match(x.alerts.at(-1),/Disk space/);
    assert.equal(x.app.status().phase,"Recording");
    event(x.tasks[0],{event:"checkpoint",seconds:45.8});
    event(x.tasks[0],{event:"state",state:"Paused"});
    assert.equal(x.app.status().checkpointSeconds,45.8);
    event(x.tasks[0],{event:"fileOpened"});
    assert.equal(x.app.status().checkpointSeconds,null);
  });

  await asyncTest("Startup discovers interrupted recordings without capture; clicking recover exports one file", async () => {
    const item={id:"test-uuid",name:"Call.m4a",checkpoints:3,path:"/tmp/journal",unsealed:true};
    let list=[item];
    const x=setup({recoveries:()=>list,recover:args=>{
      assert.equal(args[1],"~/Music/TapeBar");
      assert.equal(args[2],"test-uuid");
      list=[];
      return {path:"/tmp/Call.m4a",warning:"Unsealed tail retained."};
    }});
    await settle();
    assert.equal(x.tasks.length,0);
    assert.equal(x.dialogs.length,0);
    assert.equal(x.app.status().recoveries,1);
    assert.match(x.alerts.at(-1),/interrupted recording/);
    const recovery=find(x.menus[0].menu(),"Recover interrupted recording");
    find(recovery.menu[0].menu,"Recover recording").fn();
    assert.equal(x.app.status().recovering,true);
    assert.equal(x.app.record(),false);
    await settle();
    assert.equal(x.app.status().recovering,false);
    assert.equal(x.app.status().lastFile,"/tmp/Call.m4a");
    assert.equal(x.app.status().recoveries,0);
    assert.match(x.alerts.at(-1),/Recovered Call.m4a/);
  });

  await asyncTest("onSaved also gets recovered recordings, but not failed recoveries", async () => {
    const item={id:"id1",name:"Call.m4a",checkpoints:2,path:"/tmp/journal",unsealed:false};
    let result={error:"Not enough disk space"};
    const x=setup({recoveries:()=>[item],recover:()=>result});
    const got=[];
    x.app.onSaved=r=>got.push({...r});
    const recover=()=>find(find(x.menus[0].menu(),"Recover interrupted recording").menu[0].menu,"Recover recording").fn();
    await settle(); recover(); await settle();
    assert.equal(got.length,0);
    result={path:"/tmp/Call.m4a"};
    recover(); await settle();
    const details={path:"/tmp/Call.m4a",source:null,app:null,hasSignal:null,recovered:true};
    assert.deepEqual(got,[{...details,layout:null}]); // made before 0.7.1, or from one input
    for (const layout of ["separate","mixed","other"]) {
      result={path:"/tmp/Call.m4a",layout};
      recover(); await settle();
      assert.deepEqual(got.at(-1),{...details,layout:layout==="other"?null:layout});
    }
  });

  await asyncTest("A failing onSaved is logged and does not affect the recording", async () => {
    for (const bad of [()=>{throw new Error("sync");},async()=>{throw new Error("async");},()=>Promise.reject(),"text"]) {
      const x=setup();
      x.app.onSaved=bad;
      x.app.record();
      event(x.tasks[0],{event:"state",state:"Recording"});
      event(x.tasks[0],{event:"saved",path:"/tmp/call.m4a",hasSignal:true});
      await settle();
      assert.equal(x.errors.length,1);
      assert.match(x.errors[0],/onSaved failed/);
      assert.equal(x.app.status().phase,"Recording");
      x.tasks[0].done(0,"exit");
      assert.equal(x.app.status().lastError,null);
      assert.match(x.alerts.at(-1),/Saved call.m4a/);
    }
  });

  await asyncTest("A command that fails in onSaved is logged with its own error text", async () => {
    const x=setup();
    x.app.onSaved=async()=>{throw Object.assign(new Error("whisper-cli exited with status 3"),{stderr:"error: model file not found\n"});};
    x.app.record();
    event(x.tasks[0],{event:"saved",path:"/tmp/call.m4a",hasSignal:true});
    await settle();
    assert.match(x.errors[0],/exited with status 3\nerror: model file not found$/);
  });

  await asyncTest("Failed recovery preserves the offer and allows retry as WAV", async () => {
    const item={id:"id1",name:"Call.m4a",checkpoints:2,path:"/tmp/journal",unsealed:false};
    let args;
    const x=setup({recoveries:[item],recover:a=>{args=a;return {error:"Not enough disk space"};}});
    await settle();
    find(find(x.menus[0].menu(),"Recover interrupted recording").menu[0].menu,"Recover as WAV").fn();
    await settle();
    assert.equal(args[3],"--wav");
    assert.equal(x.app.status().recoveries,1);
    assert.match(x.app.status().lastError,/Not enough disk space/);
    assert.match(x.alerts.at(-1),/Original checkpoints kept/);
  });

  await asyncTest("No sealed checkpoint is not offered as a successful recovery", async () => {
    const x=setup({recoveries:[{id:"id2",name:"Short call.wav",checkpoints:0,path:"/tmp/journal",unsealed:true}]});
    await settle();
    const options=find(x.menus[0].menu(),"Recover interrupted recording").menu[0].menu;
    assert.ok(find(options,"No sealed checkpoints"));
    assert.ok(find(options,"Open checkpoint folder"));
    assert.equal(find(options,"Recover recording"),undefined);
  });

  await asyncTest("Microphone lost during a mixed recording alerts once, then again only after it returned", async () => {
    const x=setup({saved:{permissionGuideSeen:true,source:"system-mic"}});
    await settle();
    x.app.record();
    event(x.tasks[0],{event:"state",state:"Recording"});
    const meter=micRecent=>{
      event(x.tasks[0],{event:"meter",db:-20,seconds:1,signalSeen:true});
      event(x.tasks[0],{event:"mixMeter",speakerDB:-20,micDB:-30,speakerSeen:true,micSeen:true,speakerRecent:true,micRecent});
    };
    const lost=()=>x.alerts.filter(a=>/Microphone stopped/.test(a)).length;
    meter(true); x.advance(1000); assert.equal(lost(),0);
    meter(false); x.advance(1000); meter(false); x.advance(1000); assert.equal(lost(),1);
    assert.match(x.menus[0].title,/!/);
    meter(true); x.advance(1000); meter(false); x.advance(1000); assert.equal(lost(),1); // too soon to repeat
    meter(true); x.advance(20000); meter(false); x.advance(1000); assert.equal(lost(),2);
  });

  await asyncTest("Input change is announced without ending or flagging the recording", async () => {
    const x=setup({saved:{source:"mic"}});
    await settle();
    x.app.record();
    event(x.tasks[0],{event:"state",state:"Recording"});
    event(x.tasks[0],{event:"inputChanged",message:"Microphone input changed."});
    for (let i=0;i<50;i++) event(x.tasks[0],{event:"inputChanged",message:"Microphone input changed."});
    event(x.tasks[0],{event:"diagnostic",message:"Reopening microphone"});
    assert.equal(x.alerts.filter(a=>/input changed/.test(a)).length,1);
    assert.equal(x.alerts.some(a=>/Reopening/.test(a)),false);
    assert.equal(x.app.status().phase,"Recording");
    event(x.tasks[0],{event:"saved",path:"/tmp/a.wav",hasSignal:true});
    x.tasks[0].done(0,"exit");
    assert.equal(x.app.status().lastWarning,null);
  });

  await asyncTest("Interrupted recording is discarded only after confirmation; failure keeps it", async () => {
    let list=[{id:"id3",name:"Old.wav",checkpoints:0,path:"/tmp/journal",unsealed:true}], fail=true;
    const x=setup({recoveries:()=>list,discard:()=>{ if (fail) return {error:"in use"}; list=[]; return {discarded:"id3"}; }});
    await settle();
    const discards=()=>x.runs.filter(r=>r[1]?.[0]==="--discard").length;
    const open=()=>find(find(x.menus[0].menu(),"Recover interrupted recording").menu[0].menu,"Move to Trash").fn();
    open(); x.dialogs.at(-1).click(1); await settle();
    assert.equal(discards(),0);
    open(); x.dialogs.at(-1).click(0); await settle();
    assert.match(x.alerts.at(-1),/in use/);
    assert.equal(x.app.status().recoveries,1);
    fail=false; open(); x.dialogs.at(-1).click(0); await settle();
    assert.equal(discards(),2);
    assert.equal(x.app.status().recoveries,0);
  });

  await asyncTest("Filename preview names the source when no app is selected", async () => {
    for (const [source,name] of [["system","System audio"],["system-mic","System audio"],["mic","Microphone"]]) {
      const x=setup({saved:{source,filenameTemplate:"Rec_{app}",format:"wav"}});
      await settle();
      assert.ok(find(find(x.menus[0].menu(),"Preferences").menu,"Example: Rec_"+name+".wav"));
    }
  });

  await asyncTest("Reopened menu shows the last known result, not a permanent progress message", async () => {
    const x=setup();
    const recovery=()=>find(x.menus[0].menu(),"Recover interrupted recording").menu;
    assert.ok(find(recovery(),"Checking")); // nothing is known yet
    await settle();
    for (let i=0;i<3;i++) {
      x.setClock(6000); // the cache has expired, so opening starts a background check
      const menu=x.menus[0].menu();
      const recoveryRows=find(menu,"Recover interrupted recording").menu;
      assert.ok(find(recoveryRows,"No interrupted recordings found"));
      assert.equal(find(recoveryRows,"Checking"),undefined);
      const refresh=find(find(menu,"Microphone:").menu,"Refresh microphone list");
      assert.ok(refresh && !refresh.disabled);
      await settle();
    }
  });

  await asyncTest("Unreadable recordings are not described as empty", async () => {
    const x=setup({recoveries:[{id:"id9",name:"Unreadable recovery 1234",checkpoints:0,path:"/tmp/journal",unsealed:true,unreadable:true}]});
    await settle();
    const row=find(find(x.menus[0].menu(),"Recover interrupted recording").menu,"Unreadable recovery");
    assert.match(row.title,/may contain audio/);
    assert.ok(find(row.menu,"Open checkpoint folder"));
    assert.equal(find(row.menu,"No sealed checkpoints"),undefined);
    assert.equal(find(row.menu,"Recover recording"),undefined);
    find(row.menu,"Move to Trash").fn();
    assert.match(x.dialogs.at(-1).text,/may contain playable audio/);
  });

  await asyncTest("Check again reports its result; background checks stay quiet", async () => {
    let list=[];
    const x=setup({recoveries:()=>list});
    await settle();
    assert.equal(x.alerts.length,0);
    const again=()=>find(find(x.menus[0].menu(),"Recover interrupted recording").menu,"Check again").fn();
    again(); await settle();
    assert.match(x.alerts.at(-1),/No interrupted recordings found/);
    list=[{id:"a",name:"Call.wav",checkpoints:1,path:"/tmp/j",unsealed:false}];
    again(); await settle();
    assert.match(x.alerts.at(-1),/1 interrupted recording/);
    const before=x.alerts.length;
    x.setClock(6000); x.menus[0].menu(); await settle();
    assert.equal(x.alerts.length,before);
    again(); await settle();
    assert.equal(x.alerts.length,before+1); // asked for, so it answers again
  });

  await asyncTest("Template with invisible characters is rejected before it can break recording", async () => {
    const x=setup();
    await settle();
    const choose=()=>find(find(x.menus[0].menu(),"Preferences").menu,"Filename template…").fn();
    for (const bad of ["Call \u{1F468}\u200D\u{1F469}","Call\u200E_{date}","Call\u0085x"]) {
      choose(); x.prompt()(0,bad);
      assert.equal(x.writes.length,0);
      assert.match(x.alerts.at(-1),/Invalid template/);
    }
    choose(); x.prompt()(0,"Größe 🎙_{date}");
    assert.equal(JSON.parse(x.writes.at(-1)[1]).filenameTemplate,"Größe 🎙_{date}");
  });

  await asyncTest("Lost playback marks the menu bar while the microphone continues", async () => {
    const x=setup({saved:{permissionGuideSeen:true,source:"system-mic"}});
    await settle();
    x.app.record();
    event(x.tasks[0],{event:"state",state:"Recording"});
    const meter=speakerRecent=>{
      event(x.tasks[0],{event:"meter",db:-20,seconds:1,signalSeen:true});
      event(x.tasks[0],{event:"mixMeter",speakerDB:-20,micDB:-30,speakerSeen:true,micSeen:true,speakerRecent,micRecent:true});
    };
    meter(true); assert.doesNotMatch(x.menus[0].title,/!/);
    meter(false); assert.match(x.menus[0].title,/!/);
    assert.match(x.menus[0].tooltip,/Playback stopped arriving/);
  });

  console.log(count+" Hammerspoon mock scenarios passed.");
})().catch(error => { console.error(error); process.exitCode=1; });

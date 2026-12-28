// Check without a Mac that the committed helper belongs to this version of the
// Spoon. The executable contains a copy of the Info.plist it was built with.
const fs = require("node:fs");
const path = require("node:path");
const spoon = path.join(__dirname, "../TapeBar.spoon2");
const {version} = JSON.parse(fs.readFileSync(path.join(spoon, "spoon.json"), "utf8"));
const contents = path.join(spoon, "TapeBarHelper.app/Contents");
const plist = fs.readFileSync(path.join(contents, "Info.plist"));
const found = /<key>CFBundleShortVersionString<\/key>\s*<string>([^<]*)<\/string>/.exec(plist.toString("utf8"))?.[1];
let problem;
if (found !== version) problem = `The committed helper is ${found}, but the Spoon is ${version}.`;
else if (!fs.readFileSync(path.join(contents, "MacOS/TapeBar")).includes(plist)) problem = "The committed helper and its Info.plist come from different builds.";
if (problem) {
  console.log(`::error::${problem} Run ./scripts/build.sh (local build) or ./scripts/fetch-helper.sh (GitHub build), then commit the helper.`);
  process.exit(1);
}
console.log("The committed helper matches version " + version + ".");

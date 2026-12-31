const { assert, ENGINE, workflow } = require("./helper");
const { spawn } = require("node:child_process");
const fs = require("node:fs");
const path = require("node:path");

// Scripts that also run by themselves. Each gets the setup link of an empty home and fails with an exit code.
// Every script in this folder counts, so a new one can't be left out.
const scripts = fs.readdirSync(__dirname).filter((name) => /\.m?js$/.test(name) && !name.endsWith(".test.js") && !["helper.js", "network.js"].includes(name));
for (const script of scripts) {
  workflow(`${script} passes`, async (home) => {
    const child = spawn(process.execPath, [path.join(__dirname, script), home.server.entrance],
                        { env: { ...process.env, BROWSER: ENGINE }, stdio: ["ignore", "pipe", "pipe"] });
    let output = "";
    for (const stream of [child.stdout, child.stderr]) stream.on("data", (data) => { output += data; });
    const code = await new Promise((done) => child.on("close", done));
    // Printed on failure too, so the first failed check is easy to find.
    for (const line of output.split("\n")) if (/^(note|result) /.test(line)) console.log(`${script}: ${line}`);
    assert.equal(code, 0, output);
  });
}

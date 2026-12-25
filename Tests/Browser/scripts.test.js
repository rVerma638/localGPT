const { assert, ENGINE, workflow } = require("./helper");
const { spawn } = require("node:child_process");
const path = require("node:path");

// Scripts that also run by themselves. Each gets the setup link of an empty home and fails with an exit code.
for (const script of ["access.js", "session.js"]) {
  workflow(`${script} passes`, async (home) => {
    const child = spawn(process.execPath, [path.join(__dirname, script), home.server.entrance],
                        { env: { ...process.env, BROWSER: ENGINE }, stdio: ["ignore", "pipe", "pipe"] });
    let output = "";
    for (const stream of [child.stdout, child.stderr]) stream.on("data", (data) => { output += data; });
    const code = await new Promise((done) => child.on("close", done));
    assert.equal(code, 0, output);
  });
}

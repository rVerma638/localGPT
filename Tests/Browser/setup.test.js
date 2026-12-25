const { KEY, SERVER, assert, workflow } = require("./helper");
const { spawnSync } = require("node:child_process");
const test = require("node:test");

workflow("A new owner adds a provider after a wrong key", async (home) => {
  const stranger = await home.person("Stranger");
  await stranger.page.goto(home.server.origin);
  await stranger.heading("Finish setting up").waitFor();

  const owner = await home.person("Sam");
  await owner.createHome();
  assert.equal(new URL(owner.page.url()).hash, "", "the setup code leaves the address");
  await owner.tryProvider("not-the-right-key");
  await owner.alert.waitFor();
  assert.match(await owner.alert.textContent(), /key/);
  assert.deepEqual((await owner.api("GET", "/admin/providers")).body, [], "nothing is saved with a wrong key");

  await owner.tryProvider(KEY);
  await owner.turnOnModel();
  await owner.ask("Hello");
  await owner.text("Hello from the stand-in.").waitFor();
  await owner.page.reload();
  await owner.button("Hello", owner.chatList).waitFor();
});

test("The test server refuses folders outside the temporary directory", () => {
  for (const folder of [__dirname, "/", require("node:os").tmpdir(), "/tmp/../etc", "no-such-folder"]) {
    assert.equal(spawnSync(SERVER, [folder, "45871"], { timeout: 10_000 }).status, 64, folder);
  }
});

const { assert, sleep, workflow } = require("./helper");

workflow("A crash during a reply marks it as failed and sends nothing twice", async (home) => {
  const owner = await home.furnish();
  await owner.ask("Tell me [hold]");
  await owner.text("The first part").waitFor();
  await home.server.kill();
  await owner.text("isn’t answering").waitFor();
  await home.server.start();
  await owner.page.reload();
  await owner.openChat("Tell me [hold]");
  await owner.text("The server stopped before this reply finished").waitFor();
  assert.equal((await owner.savedChat()).messages.at(-1).state, "failed");
  await sleep(1000);
  assert.equal(home.provider.requests.length, 1);
  // Everything else is still there, and the next message works.
  await owner.ask("Hello");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.equal(home.provider.requests.length, 2);
});

const { assert, eventually, sleep, workflow } = require("./helper");

workflow("A reply arrives in parts and survives a reload", async (home) => {
  const owner = await home.furnish();
  await owner.ask("Tell me [hold]");
  await owner.text("The first part").waitFor();
  assert.equal(await owner.text("and the last part.").count(), 0);
  await owner.page.reload();
  await owner.openChat("Tell me [hold]");
  await owner.text("The first part").waitFor();
  home.provider.release();
  await owner.text("The first part and the last part.").waitFor();
  assert.equal(await owner.questions.count(), 1);
  assert.equal((await owner.savedChat()).messages.at(-1).state, "done");
  await owner.send("Hello again");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.equal(home.provider.requests.length, 2, "a reload sends nothing again");
});

workflow("A stopped reply stays stopped", async (home) => {
  const owner = await home.furnish();
  await owner.ask("Tell me [hold]");
  await owner.text("The first part").waitFor();
  await owner.stopReply();
  await eventually("the server saved it as stopped", async () => (await owner.savedChat()).messages.at(-1).state === "stopped");
  home.provider.release();
  await sleep(500);
  await owner.page.reload();
  await owner.openChat("Tell me [hold]");
  await owner.text("The first part").waitFor();
  assert.equal(await owner.text("last part").count(), 0);
  assert.equal(home.provider.requests.length, 1, "nothing is sent again by itself");
});

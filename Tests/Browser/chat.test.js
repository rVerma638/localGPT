const { assert, eventually, sleep, workflow } = require("./helper");

workflow("A reply arrives in parts and survives a reload", async (home) => {
  const owner = await home.furnish();
  await owner.ask("Tell me [hold]");
  await owner.text("The first part").waitFor();
  assert.equal(await owner.text("and the last part.").count(), 0);
  await owner.reload();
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
  await owner.reload();
  await owner.openChat("Tell me [hold]");
  await owner.text("The first part").waitFor();
  assert.equal(await owner.text("last part").count(), 0);
  assert.equal(home.provider.requests.length, 1, "nothing is sent again by itself");
});

/// Loads the page again with its first list of chats held back, as on a slow Mac.
async function slowStart(owner) {
  let arrive;
  const held = new Promise((done) => { arrive = done; });
  let first = true;
  await owner.page.route("**/api/chats", async (route) => {
    if (first) { first = false; await held; }
    await route.continue();
  });
  await owner.reload();
  return async () => {
    const loaded = owner.page.waitForResponse("**/api/chats");
    arrive();
    await loaded;
    await sleep(500);
  };
}

workflow("A question sent while the page is still loading stays in view", async (home) => {
  const owner = await home.furnish();
  const finish = await slowStart(owner);
  await owner.ask("Tell me [hold]");
  await owner.text("The first part").waitFor();
  await finish();
  assert.equal(await owner.questions.filter({ hasText: "Tell me [hold]" }).count(), 1);
  assert.equal(home.provider.requests.length, 1);
});

workflow("A page opened while the home is still loading stays open", async (home) => {
  const owner = await home.furnish();
  const finish = await slowStart(owner);
  await owner.goTo("People");
  await finish();
  assert.equal(await owner.page.getByRole("main").getByRole("heading", { name: "People", exact: true }).isVisible(), true);
});

workflow("A question sent while a new chat is still opening stays in view", async (home) => {
  const owner = await home.furnish();
  await owner.goTo("New chat");
  let arrive, asked;
  const held = new Promise((done) => { arrive = done; }), sent = new Promise((done) => { asked = done; });
  await owner.page.route("**/api/models", async (route) => { await held; await route.continue(); });
  // The answer to the question comes back only after the new chat has opened.
  await owner.page.route("**/api/messages", async (route) => {
    const response = await route.fetch();
    asked();
    await sleep(500);
    await route.fulfill({ response });
  });
  await owner.button("New chat").click();
  await owner.message.fill("Tell me [hold]");
  await owner.message.press("Enter");
  await sent;
  arrive();
  await owner.text("The first part").waitFor();
  assert.equal(await owner.questions.filter({ hasText: "Tell me [hold]" }).count(), 1);
  assert.equal(await owner.message.inputValue(), "", "the question isn't left in the box to be sent twice");
  assert.equal(home.provider.requests.length, 1);
});

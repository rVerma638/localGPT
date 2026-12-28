const { assert, eventually, KEY, sleep, workflow } = require("./helper");

const question = "Zoë asks: 日本語, عربي, 🦭👩‍👩‍👧?\n\n```js\nconst a = \"`x`\"; // <b>\n```\n\nAnd “quotes” \\ done.";

workflow("A chat is exported as written, and nothing else is", async (home) => {
  const owner = await home.furnish();
  await owner.ask("Another chat about a wombat");
  await owner.text("Hello from the stand-in.").waitFor();
  await owner.ask("placeholder");
  await owner.text("Hello from the stand-in.").waitFor();
  await owner.message.fill(question);
  await owner.message.press("Enter");
  await eventually("the second reply is saved", async () => {
    const { messages } = await owner.savedChat();
    return messages.length === 4 && messages.at(-1).state === "done";
  });
  const { chat } = await owner.savedChat();
  assert.equal((await owner.api("PATCH", "/chats/" + chat.id, { title: "../Zoë: *plan*? 🦭\u202Egpj." })).status, 200);
  await owner.reload();
  await owner.openChat(/Zoë/);
  await owner.questions.nth(1).waitFor();
  const sent = home.provider.requests.length;

  const json = await owner.exportChat("JSON");
  assert.equal(json.name, "Zoë plan 🦭gpj.json");
  const data = JSON.parse(json.text);
  assert.deepEqual(Object.keys(data), ["format", "version", "exported", "title", "model", "provider", "messages"]);
  assert.equal(data.title, "../Zoë: *plan*? 🦭\u202Egpj.");
  assert.deepEqual(data.messages.map(({ role, text, state }) => [role, text, state]), [
    ["user", "placeholder", "done"], ["assistant", "Hello from the stand-in.", "done"], ["user", question, "done"], ["assistant", "Hello from the stand-in.", "done"]]);

  const markdown = await owner.exportChat("Markdown");
  assert.match(markdown.name, /^Zoë.*\.md$/);
  assert.ok(markdown.text.includes(`\n\n## Question\n\n${question}\n\n## Reply\n\n`), "the question is kept exactly");
  assert.ok(markdown.text.startsWith("# ../Zoë: \\*plan\\*? "), markdown.text.slice(0, 60));

  const { body: [model] } = await owner.api("GET", "/models");
  for (const { text } of [json, markdown]) {
    for (const secret of [KEY, await owner.session(), chat.id, model.providerID, home.provider.address, "wombat"]) assert.ok(!text.includes(secret), secret);
  }
  assert.equal(home.provider.requests.length, sent, "an export asks the provider nothing");
  // The menu closes, and the keyboard goes on from it.
  assert.equal(await owner.page.evaluate(() => document.activeElement.ariaLabel), "Chat options");
});

workflow("An export names the passages a reply cites, and closes a stopped code block", async (home) => {
  const owner = await home.furnish();
  await owner.addFile("Boiler.txt", "The boiler code is 4417.\nThe filter is changed every spring.");
  await owner.goTo("New chat");
  await owner.button("Ask files").click();
  await owner.page.getByRole("checkbox", { name: /Boiler/ }).check();
  await owner.send("What is the boiler code?");
  await owner.page.getByLabel("Sources").waitFor();
  const cited = JSON.parse((await owner.exportChat("JSON")).text).messages[1];
  assert.equal(cited.sources.length, 1);
  assert.equal(cited.sources[0].marker, "S1");
  assert.equal(cited.sources[0].title, "Boiler.txt");
  assert.deepEqual(Object.keys(cited.sources[0]), ["marker", "title", "place"]);
  assert.match((await owner.exportChat("Markdown")).text, /\n\nSources:\n\n- \[S1\] Boiler\.txt, Lines? 1/);

  await owner.ask("Show me [code]");
  await owner.page.locator("pre").waitFor();
  await owner.stopReply();
  await eventually("the reply is saved as stopped", async () => (await owner.savedChat()).messages.at(-1).state === "stopped");
  await owner.button("Send again").waitFor();
  const { text } = await owner.exportChat("Markdown");
  assert.match(text, /```python\nprint\('é 🦭'\)\n```\n\n> \S/);
  home.provider.release();
});

workflow("Signing out during an export saves nothing", async (home) => {
  const owner = await home.furnish();
  await owner.ask("Something private");
  await owner.text("Hello from the stand-in.").waitFor();
  const { chat } = await owner.savedChat();
  const saved = [];
  owner.page.on("download", (file) => saved.push(file.suggestedFilename()));
  let arrive, asked;
  const held = new Promise((done) => { arrive = done; }), started = new Promise((done) => { asked = done; });
  await owner.page.route("**/api/chats/" + chat.id, async (route) => {
    const response = await route.fetch();
    asked();
    await held;
    await route.fulfill({ response });
  });
  await owner.page.getByLabel("Chat options").click();
  await owner.button("Export as JSON").click();
  await started;
  await owner.button("Sign out Sam").click();
  await owner.signInPage.waitFor();
  arrive();
  await sleep(500);
  assert.deepEqual(saved, []);
  assert.equal(await owner.page.getByText("Chat exported.").count(), 0);
});

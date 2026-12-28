const { assert, eventually, sleep, workflow } = require("./helper");

/// Notes everything the stand-in provider is asked, also what isn't a question, and everything a page asks elsewhere.
function watchOutside(home, person) {
  const outside = [];
  home.provider.server.on("request", (request) => outside.push("provider: " + request.url));
  person.page.on("request", (request) => { if (!/^(data|blob):/.test(request.url()) && !request.url().startsWith(home.server.origin)) outside.push("page: " + request.url()); });
  return outside;
}
const wide = (page) => page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; });

workflow("Without a provider or a key, a demo chat answers, stops, reloads and reopens", async (home) => {
  const owner = await home.person("Sam");
  const outside = watchOutside(home, owner);
  await owner.createHome();
  await owner.button("New chat").click();
  await owner.text("No models yet").waitFor();
  assert.equal(await owner.message.count(), 0, "nothing starts the demo by itself");
  await owner.button("Try the offline demo").click();
  await owner.heading("Offline demo").waitFor();
  await owner.text("no AI model answers").waitFor();
  await owner.text("It can’t read files.").waitFor();
  assert.equal(await owner.button(/Ask files/).count(), 0, "it offers no files");
  assert.equal(await owner.page.getByLabel("Model", { exact: true }).count(), 0, "it offers no other model");

  await owner.send("Is anyone there? <b>");
  await owner.text("no AI model read your message").waitFor();
  await owner.text("Demo reply, not an AI answer. Nothing was sent to a provider.").waitFor();
  await owner.text("This is the offline demo.").waitFor();
  await owner.text("Scripted Replies · Offline demo").waitFor();
  assert.match(await owner.page.locator(".message:not(.user)").last().textContent(), /Is anyone there\? <b>/);

  // Stopping, and what is offered afterwards.
  await owner.send("Please go on");
  await owner.button("Stop").click();
  await owner.text("Stopped. This was a demo reply, and nothing was sent to a provider.").waitFor();
  await owner.button("Send again").waitFor();
  assert.equal(await owner.page.getByText("may be charged").count(), 0, "a demo costs nothing");
  assert.equal((await owner.savedChat()).messages.at(-1).state, "stopped");

  await owner.reload();
  await owner.text("Stopped. This was a demo reply").waitFor();
  await owner.goTo("Your account");
  await owner.openChat("Is anyone there? <b>");
  await owner.button("Send again").click();
  await eventually("a second whole reply", async () => await owner.page.getByText("Demo reply, not an AI answer.").count() === 2);
  await owner.text("You began with: “Is anyone there? <b>”").waitFor();
  const { chat, messages } = await owner.savedChat();
  assert.equal(chat.demo, true);
  assert.deepEqual(messages.filter(({ role }) => role === "assistant").map(({ state }) => state), ["done", "stopped", "done"]);

  // The next chat isn't a demo.
  await owner.button("New chat").click();
  await owner.text("No models yet").waitFor();
  assert.equal(await owner.message.count(), 0);
  assert.deepEqual(outside, [], "nothing left the home");
  assert.deepEqual((await owner.api("GET", "/models")).body, [], "it never becomes a model");
});

workflow("The demo is for one chat and changes neither the chosen model nor the files", async (home) => {
  const owner = await home.furnish();
  await owner.page.getByRole("checkbox", { name: /family[- ]small/i }).check();
  await eventually("both models are on", async () => (await owner.api("GET", "/models")).body.length === 2);
  await owner.addFile("Week.txt", "The picnic is on Friday.");
  await owner.goTo("New chat");
  const picker = owner.page.getByLabel("Model", { exact: true });
  const saved = owner.page.waitForResponse("**/api/models/preferred");
  await picker.selectOption({ label: await picker.getByRole("option", { name: /small/i }).textContent() });
  await saved;
  const chosen = async () => (await owner.api("GET", "/models")).body.filter(({ preferred }) => preferred).map(({ model }) => model);
  assert.deepEqual(await chosen(), ["family-small"]);
  await owner.button("Ask files").click();
  await owner.page.getByRole("checkbox", { name: /^Week/ }).check();
  await owner.button("Ask files (1)").waitFor();
  assert.ok(!(await picker.textContent()).includes("Offline demo"), "the demo isn't among the models");

  // By keyboard, with what was written kept.
  const outside = watchOutside(home, owner);
  await owner.message.fill("What about the picnic?");
  await owner.button("Try the offline demo").press("Enter");
  await owner.heading("Offline demo").waitFor();
  await eventually("the keyboard is in the message box", () => owner.message.evaluate((node) => node === document.activeElement));
  assert.equal(await owner.message.inputValue(), "What about the picnic?");
  await owner.button("Leave the demo").press("Enter");
  await picker.waitFor();
  assert.match(await picker.evaluate((node) => node.selectedOptions[0].textContent), /small/i);
  await owner.button("Ask files (1)").waitFor();

  await owner.button("Try the offline demo").click();
  await owner.heading("Offline demo").waitFor();
  await owner.message.press("Enter");
  await owner.text("Demo reply, not an AI answer.").waitFor();
  assert.deepEqual((await owner.savedChat()).chat.files, []);
  assert.deepEqual(outside, [], "nothing went to the provider that is there");
  assert.deepEqual(await chosen(), ["family-small"], "the choice is as it was");

  // A demo that can't start says so. It doesn't become a question to a provider.
  await owner.goTo("New chat");
  await owner.button("Ask files (1)").waitFor();
  await owner.button("Try the offline demo").click();
  await owner.heading("Offline demo").waitFor();
  await owner.page.route("**/api/messages", (route) => route.abort());
  await owner.message.fill("Still there?");
  await owner.message.press("Enter");
  await owner.alert.waitFor();
  assert.equal(await owner.message.inputValue(), "Still there?");
  await owner.heading("Offline demo").waitFor();
  await owner.page.unroute("**/api/messages");
  await owner.message.press("Enter");
  await owner.text("You wrote: “Still there?”").waitFor();
  assert.deepEqual(outside, []);

  // An ordinary chat still goes to the model that was chosen.
  await owner.goTo("New chat");
  await owner.button("Ask files (1)").waitFor();
  await owner.send("A real one");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.equal((await owner.savedChat()).chat.model, "family-small");
  assert.equal(home.provider.requests.length, 1);
});

workflow("A stopped demo is asked again in a demo, on a small phone too", async (home) => {
  const owner = await home.furnish();
  const outside = watchOutside(home, owner);
  await owner.page.setViewportSize({ width: 320, height: 640 });
  await owner.goTo("New chat");
  const start = owner.button("Try the offline demo");
  await start.scrollIntoViewIfNeeded();
  assert.ok((await start.boundingBox()).height >= 40);
  await start.click();
  await owner.heading("Offline demo").waitFor();
  await owner.button("Leave the demo").scrollIntoViewIfNeeded();
  assert.equal(await wide(owner.page), 0, "it fits");
  await owner.send("Hello demo");
  await owner.button("Stop").click();
  await owner.button("Ask in a new chat").waitFor();
  assert.equal(await wide(owner.page), 0, "the chat fits");
  await owner.button("Ask in a new chat").click();
  await owner.text("It can’t read files.").waitFor();
  assert.equal(await owner.message.inputValue(), "Hello demo");
  await sleep(300);
  assert.equal((await owner.api("GET", "/chats")).body.length, 1, "nothing is sent until someone does");
  assert.deepEqual(outside, []);
});

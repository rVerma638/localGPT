const { assert, eventually, workflow } = require("./helper");

const news = (person) => person.page.locator("section", { has: person.page.getByRole("heading", { name: "New", exact: true }) });
const nav = (person) => person.page.locator("nav #digests");
const soon = (seconds = 3) => ({ frequency: "once", at: Date.now() / 1000 + seconds, zone: "UTC" });

/// A digest that runs by itself in a few seconds.
async function schedule(person, name, file) {
  const { body } = await person.api("POST", "/digests", { name, files: [file] });
  const { id } = body.digests.find((digest) => digest.name === name);
  assert.equal((await person.api("POST", `/digests/${id}/schedules`, soon())).status, 200);
}

async function textFile(person) {
  await person.addFile("Week.md", "- [ ] renew permit\n");
  return (await person.api("GET", "/files")).body.files[0].entry.id;
}

workflow("New results are counted until they are opened, for their person only", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  const kim = await home.member(owner);
  await owner.ask("Hello");
  await owner.text("Hello from the stand-in.").waitFor();
  const { chat } = await owner.savedChat();
  const file = await textFile(owner);
  await owner.goTo("New chat");
  assert.equal(await nav(owner).locator(".new").isVisible(), false);

  // The page is open somewhere else when they arrive.
  await schedule(owner, "Open items", file);
  await owner.api("POST", "/tasks", { name: "Morning news", prompt: "What is on today?", provider: chat.providerID, model: chat.model, limit: { tokens: 1_000_000 }, when: soon() });
  const [{ id, scope }] = (await owner.api("GET", "/tasks")).body.tasks;
  assert.equal((await owner.api("POST", `/tasks/${id}/approval`, { scope, days: 1 })).status, 200);
  await nav(owner).getByText("2 new").waitFor({ timeout: 40_000 });
  assert.match(await page.locator(".notice").textContent(), /^(New in Digests: (Open items|Morning news)\.|2 new results in Digests\.)$/);

  // A reload keeps them. Listing them doesn't mark them.
  await page.reload();
  await nav(owner).getByText("2 new").waitFor();
  await owner.goTo("Digests");
  assert.equal(await news(owner).getByRole("listitem").count(), 2);
  await page.reload();
  await nav(owner).getByText("2 new").waitFor();

  // On a phone the count is on the menu, and the link leads to the result itself.
  await page.setViewportSize({ width: 320, height: 640 });
  await owner.button("Menu 2 new").waitFor();
  await owner.goTo("Digests");
  if (process.env.SCREENSHOTS) await page.screenshot({ path: process.env.SCREENSHOTS + "/notices-phone.png" });
  assert.equal(await page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits a small phone");
  await news(owner).getByRole("button", { name: /^Open Open items/ }).press("Enter");
  await owner.button("Menu 1 new").waitFor();
  assert.match(await page.evaluate(() => document.activeElement.textContent), /Open items.*renew permit/, "the keyboard is at the result");
  await news(owner).getByRole("button", { name: /^Open Morning news/ }).press("Enter");
  await owner.text("Hello from the stand-in.").waitFor();
  await owner.button("Menu").waitFor();
  await page.reload();
  await owner.button("Menu").waitFor();
  assert.deepEqual((await owner.api("GET", "/notices")).body, []);

  // Nobody else hears of it, also not on the same browser.
  await kim.goTo("Digests");
  assert.equal(await kim.page.getByText(/Open items|Morning news|\d new/).filter({ visible: true }).count(), 0);
}, { tasks: true });

workflow("Signing out clears notices from a shared screen", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await home.member(owner);
  const file = await textFile(owner);
  await schedule(owner, "First", file);
  await schedule(owner, "Second", file);
  await nav(owner).getByText("2 new").waitFor({ timeout: 40_000 });
  await owner.button("Sign out Sam").click();
  await owner.signInPage.waitFor();
  assert.equal(await page.locator(".notice").textContent(), "");
  assert.equal(await page.getByText(/First|Second|\d new/).count(), 0);

  // Someone else signs in on the shared screen, and then the first person again.
  await page.getByLabel("Name").fill("Kim");
  await page.getByLabel("Password").fill(home.people[1].password);
  await owner.button("Sign in").click();
  await owner.button("Sign out Kim").waitFor();
  await owner.goTo("Digests");
  assert.equal(await page.getByText(/First|Second|\d new/).filter({ visible: true }).count(), 0);
  await owner.button("Sign out Kim").click();
  await owner.signInPage.waitFor();
  await owner.signIn();
  await nav(owner).getByText("2 new").waitFor();
  await owner.goTo("Digests");
  await owner.button("Mark all as opened").press("Enter");
  await eventually("nothing is new", async () => (await owner.api("GET", "/notices")).body.length === 0);
  await news(owner).waitFor({ state: "hidden" });
  assert.equal(await page.evaluate(() => document.activeElement.textContent), "Digests");
  assert.ok(await owner.text("renew permit").isVisible(), "the results are still there");
});

workflow("An answer that someone is reading isn't announced as new", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await owner.ask("Hello");
  await owner.text("Hello from the stand-in.").waitFor();
  const { chat } = await owner.savedChat();
  await owner.api("POST", "/tasks", { name: "Morning news", prompt: "Tell me [hold]", provider: chat.providerID, model: chat.model, limit: { tokens: 1_000_000 }, when: soon() });
  const [{ id, scope }] = (await owner.api("GET", "/tasks")).body.tasks;
  await owner.api("POST", `/tasks/${id}/approval`, { scope, days: 1 });
  await owner.goTo("Digests");
  await page.getByRole("button", { name: /^Open the chat of Morning news/ }).click({ timeout: 40_000 });
  await owner.text("The first part").waitFor();
  assert.deepEqual((await owner.api("GET", "/notices")).body, [], "it isn't over yet");
  home.provider.release();
  await owner.text("and the last part.").waitFor();
  assert.equal((await owner.api("GET", "/notices")).body.length, 1);
  await eventually("the page marks it", async () => (await owner.api("GET", "/notices")).body.length === 0, 25_000);
  assert.equal(await nav(owner).locator(".new").isVisible(), false);
  assert.equal(await page.locator(".notice").textContent(), "");
}, { tasks: true });

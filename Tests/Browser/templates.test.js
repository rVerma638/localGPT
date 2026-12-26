const { assert, eventually, workflow } = require("./helper");

const open = async (person) => { await person.button("Templates").click(); await person.button("New template").waitFor(); };
const use = (person, name) => person.page.locator(".templates .use").filter({ hasText: name });

async function save(person, name, text) {
  await person.button("New template").click();
  const dialog = person.page.getByRole("dialog", { name: "New template" });
  await dialog.getByLabel("Name").fill(name);
  if (text !== undefined) await dialog.getByLabel("Text").fill(text);
  await person.button("Save", dialog).click();
  await dialog.waitFor({ state: "detached" });
}

workflow("A template goes into the message, and only Send sends it", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  const text = "Plan dinners for:\n<img src=x onerror=\"window.hacked = 1\"> 🦭";
  await owner.goTo("New chat");
  let sent = 0;
  page.on("request", (request) => { if (request.url().endsWith("/api/messages")) sent++; });
  await owner.message.fill("Half a thought");
  await open(owner);
  // A new one starts with what is written, which stays in the box.
  await owner.button("New template").click();
  assert.equal(await page.getByRole("dialog").getByLabel("Text").inputValue(), "Half a thought");
  await page.keyboard.press("Escape");
  assert.equal(await owner.message.inputValue(), "Half a thought");
  await save(owner, "Weekly <b>plan</b>", text);
  assert.equal(await page.evaluate(() => document.activeElement.textContent), "Templates", "the keyboard goes on from where it was");
  assert.equal(await page.locator(".templates b, .templates img").count(), 0);
  await use(owner, "Weekly").press("Enter");
  assert.equal(await owner.message.inputValue(), "Half a thought\n\n" + text);
  assert.equal(await page.evaluate(() => document.activeElement.ariaLabel), "Message");
  assert.equal(await use(owner, "Weekly").isVisible(), false, "the list closes");

  // A reload keeps the message and the template. Nothing has been sent.
  await owner.reload();
  await owner.message.waitFor();
  assert.equal(await owner.message.inputValue(), "Half a thought\n\n" + text);
  assert.equal(sent, 0);
  assert.equal(home.provider.requests.length, 0);
  await owner.message.press("Enter");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.deepEqual(home.provider.requests, ["Half a thought\n\n" + text]);

  // Also in a chat that has started. A changed template leaves the draft alone.
  await owner.message.fill("");
  await open(owner);
  await owner.button("Edit Weekly <b>plan</b>").click();
  const dialog = page.getByRole("dialog", { name: "Change a template" });
  await dialog.getByLabel("Name").fill("Soup");
  await dialog.getByLabel("Text").fill("Which soup?");
  await owner.button("Save", dialog).click();
  await dialog.waitFor({ state: "detached" });
  assert.equal(await owner.message.inputValue(), "");
  await use(owner, "Soup").click();
  assert.equal(await owner.message.inputValue(), "Which soup?");
  await open(owner);
  await owner.button("Edit Soup").click();
  await owner.pressTwice("Remove template", "Remove it for good?", page.getByRole("dialog"));
  await owner.text("No templates yet.").waitFor();
  assert.equal(await owner.message.inputValue(), "Which soup?");
  assert.equal(home.provider.requests.length, 1);
  assert.equal(await page.evaluate(() => window.hacked), undefined);
});

workflow("Templates stay with their owner, also on a shared browser", async (home) => {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  await owner.goTo("New chat");
  await open(owner);
  await save(owner, "Surprise party", "Plan a surprise");
  await owner.button("Sign out Sam").click();
  await owner.signInPage.waitFor();
  await owner.page.getByLabel("Name", { exact: true }).fill("Kim");
  await owner.page.getByLabel("Password", { exact: true }).fill(kim.password);
  await owner.button("Sign in").click();
  await owner.newChatPage.waitFor();
  await open(owner);
  await owner.text("No templates yet.").waitFor();
  assert.equal(await owner.page.getByText(/surprise/i).count(), 0);
});

workflow("Templates fit a small phone", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await page.setViewportSize({ width: 320, height: 640 });
  await owner.goTo("New chat");
  await open(owner);
  await save(owner, "A".repeat(60), "word ".repeat(400));
  await use(owner, "AAA").waitFor();
  const outside = () => page.evaluate(() => [...document.querySelectorAll("main :is(button, select, textarea), dialog *")].filter((node) => node.offsetWidth && (node.getBoundingClientRect().right > innerWidth || node.getBoundingClientRect().left < 0)).map((node) => node.outerHTML.slice(0, 90)));
  assert.deepEqual(await outside(), []);
  const [files, templates, send] = await Promise.all(["Ask files", "Templates", "Send"].map((name) => owner.button(name).boundingBox()));
  assert.ok(Math.abs(files.y - send.y) < 10 && Math.abs(templates.y - send.y) < 10, "one row of buttons");
  await owner.button("Edit " + "A".repeat(60)).click();
  assert.deepEqual(await outside(), []);
  if (process.env.SCREENSHOTS) await page.screenshot({ path: process.env.SCREENSHOTS + "/template-dialog.png" });
  await page.keyboard.press("Escape");
  if (process.env.SCREENSHOTS) await page.screenshot({ path: process.env.SCREENSHOTS + "/templates-phone.png" });
  await use(owner, "AAA").click();
  await eventually("the message fits the window", async () => (await owner.message.boundingBox()).height < 330);
  assert.ok(await owner.button("Send").isVisible());
});

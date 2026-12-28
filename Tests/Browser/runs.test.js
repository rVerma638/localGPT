const { assert, eventually, workflow } = require("./helper");

const history = (person) => person.page.locator("section", { has: person.page.getByRole("heading", { name: "Question history", exact: true }) });
const rows = (person, name) => history(person).getByRole("listitem").filter({ hasText: name });
const focused = (page) => page.evaluate(() => document.activeElement.dataset.row ?? document.activeElement.textContent);

/// An owner whose model has answered once, so it can be scheduled.
async function ready(home) {
  const owner = await home.furnish();
  await owner.ask("Hello");
  await owner.text("Hello from the stand-in.").waitFor();
  const { chat } = await owner.savedChat();
  const asked = () => home.provider.requests.filter((text) => text !== "Hello");
  /// Schedules questions for a few seconds from now, and approves those that should be sent.
  const schedule = async (...questions) => {
    const at = Date.now() / 1000 + 5;
    for (const { name, prompt, approved = true } of questions) {
      const { status, body } = await owner.api("POST", "/tasks", { name, prompt, provider: chat.providerID, model: chat.model, limit: { tokens: 1_000_000 }, when: { zone: "UTC", frequency: "once", at } });
      assert.equal(status, 200, JSON.stringify(body));
      if (approved) await approve(name);
    }
  };
  const approve = async (name) => {
    const { id, scope } = (await owner.api("GET", "/tasks")).body.tasks.find((task) => task.name === name);
    assert.equal((await owner.api("POST", `/tasks/${id}/approval`, { scope, days: 30 })).status, 200);
  };
  return { owner, asked, schedule, approve };
}

workflow("A scheduled question is cancelled while it is answered, and sent again only after a yes", async (home) => {
  const { owner, asked, schedule } = await ready(home);
  const { page } = owner;
  const kim = await home.member(owner);
  await schedule({ name: "Long read", prompt: "Tell me [hold]" });
  await owner.goTo("Digests");

  // By keyboard. The part that had arrived stays in its chat.
  const cancel = page.getByRole("button", { name: /^Cancel: Long read/ });
  await cancel.waitFor({ timeout: 30_000 });
  await rows(owner, "In progress").waitFor();
  await cancel.press("Enter");
  await rows(owner, "Long read").getByText("Stopped", { exact: true }).waitFor();
  assert.match(await focused(page), /^question-/, "the keyboard goes on from the run");
  assert.equal(await cancel.count(), 0);
  assert.equal(asked().length, 1);

  // The provider had it, so one press isn't enough. Leaving sends nothing.
  const again = page.getByRole("button", { name: /^Try again: Long read/ });
  await again.press("Enter");
  await owner.text("it may be answered and charged twice").waitFor();
  assert.equal(await focused(page), "Don’t send it");
  await page.keyboard.press("Escape");
  await again.waitFor();
  assert.equal(await focused(page), "Try again");
  await again.click();
  await owner.button("Don’t send it").click();
  await again.waitFor();
  assert.equal(asked().length, 1);

  // The question stays open while the page looks for news, also on a small phone.
  await page.setViewportSize({ width: 320, height: 640 });
  await again.click();
  await page.waitForResponse((response) => response.url().endsWith("/api/tasks"));
  await owner.button("Send it once more").waitFor();
  assert.equal(await page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits");
  for (const button of await history(owner).getByRole("button").all()) assert.ok((await button.boundingBox()).height >= 40, "easy to press");
  await owner.button("Send it once more").dblclick();
  await rows(owner, "You asked for this again").getByText("In progress", { exact: true }).waitFor();
  assert.equal(await rows(owner, "Long read").count(), 2, "the first one stays");
  await rows(owner, "Tried again").getByText("Stopped", { exact: true }).waitFor();
  assert.match(await focused(page), /^question-/, "the keyboard goes on from the new run");
  await eventually("the provider has it", () => asked().length === 2);
  home.provider.release();
  await rows(owner, "You asked for this again").getByText("Completed", { exact: true }).waitFor({ timeout: 20_000 });
  assert.match(await focused(page), /^question-/, "also when it is over");
  assert.equal(await history(owner).getByText("New", { exact: true }).count(), 0, "what someone does themselves isn’t news");
  assert.equal(asked().length, 2, "a double click sends it once");
  assert.equal(await page.getByRole("button", { name: /^(Try again|Cancel): / }).count(), 0, "a finished run and one that was repeated offer nothing");

  // Someone else sees none of it, and can't reach it either.
  await kim.goTo("Digests");
  await kim.text("No question has run yet.").waitFor();
  const [{ id }] = (await owner.api("GET", "/tasks")).body.runs;
  for (const [what, body] of [["cancel", {}], ["retry", { acceptRepeat: true }]]) assert.equal((await kim.api("POST", `/task-runs/${id}/${what}`, body)).status, 404);
  assert.equal(asked().length, 2);
}, { tasks: true });

workflow("A run that wasn’t sent is tried again with one press, and only once", async (home) => {
  const { owner, asked, schedule, approve } = await ready(home);
  const { page } = owner;
  await schedule({ name: "Bins", prompt: "Which bins go out?", approved: false });
  await owner.goTo("Digests");
  const again = page.getByRole("button", { name: /^Try again: Bins/ });
  await again.waitFor({ timeout: 30_000 });
  await rows(owner, "Bins").getByText("Skipped", { exact: true }).waitFor();

  // It still isn't approved, so asking sends nothing and says why.
  await again.press("Enter");
  await rows(owner, "You asked for this again").getByText("Skipped", { exact: true }).waitFor();
  assert.equal(await again.count(), 1, "only the newest one can be tried again");
  assert.equal(asked().length, 0);
  assert.ok((await rows(owner, "You asked for this again").locator("p.bad").first().textContent()).length > 10, "it says why");

  // Two windows ask at the same time.
  await approve("Bins");
  const other = await page.context().newPage();
  await other.goto(home.server.origin);
  await other.getByRole("button", { name: /^Digests( \d+ new)?$/ }).click();
  const second = other.getByRole("button", { name: /^Try again: Bins/ });
  await second.waitFor();
  await Promise.all([again.click(), second.click()]);
  await rows(owner, "Bins").getByText("Completed", { exact: true }).waitFor({ timeout: 20_000 });
  assert.equal(await rows(owner, "Bins").count(), 3);
  assert.deepEqual(asked(), ["Which bins go out?"]);
  await page.getByRole("button", { name: /^Open the chat of Bins/ }).click();
  await owner.text("Hello from the stand-in.").waitFor();
  await other.close();
}, { tasks: true });

workflow("After a crash nothing is sent again until its person asks", async (home) => {
  const { owner, asked, schedule } = await ready(home);
  const { page } = owner;
  await schedule({ name: "Long read", prompt: "Tell me [hold]" });
  await owner.goTo("Digests");
  await page.getByRole("button", { name: /^Cancel: Long read/ }).waitFor({ timeout: 30_000 });
  await eventually("the provider has it", () => asked().length === 1);
  await home.server.kill();
  // What can't reach Home says so, and the list stays.
  await page.getByRole("button", { name: /^Cancel: Long read/ }).click();
  await rows(owner, "Long read").getByText("isn’t answering").waitFor();
  await home.server.start();
  await rows(owner, "Long read").getByText("Failed", { exact: true }).waitFor({ timeout: 20_000 });
  assert.equal(asked().length, 1);

  // A run whose sending isn't known stays marked so, and needs the same yes. Home stopping at that very moment can't be
  // timed here, so the list says it did.
  let sent;
  await page.route("**/api/tasks", async (route) => {
    const response = await route.fetch(), body = await response.json();
    const run = body.runs.at(-1);
    Object.assign(run, { outcome: "unknown", status: "uncertain", chat: null, state: null, retry: run.retriedBy ? null : "mayRepeat", problem: "Home stopped while this was being sent." });
    await route.fulfill({ response, json: body });
  });
  await page.route("**/api/task-runs/*/retry", (route) => { sent = route.request().postDataJSON(); return route.continue(); });
  await rows(owner, "Long read").getByText("Not known", { exact: true }).waitFor({ timeout: 20_000 });
  await page.getByRole("button", { name: /^Try again: Long read/ }).click();
  assert.equal(sent, undefined, "nothing is asked before the yes");
  await owner.button("Send it once more").click();
  await rows(owner, "You asked for this again").waitFor();
  assert.deepEqual(sent, { acceptRepeat: true });
  await eventually("the provider has it", () => asked().length === 2);
  await page.unrouteAll({ behavior: "wait" });
  home.provider.release();
  await rows(owner, "You asked for this again").getByText("Completed", { exact: true }).waitFor({ timeout: 20_000 });
}, { tasks: true });

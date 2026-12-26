const { assert, eventually, workflow } = require("./helper");

const section = (person, name) => person.page.locator("section", { has: person.page.getByRole("heading", { name, exact: true }) });
const row = (person, name) => section(person, "Scheduled questions").getByRole("listitem").filter({ hasText: name });
// The form for a new digest has a name too, so only this form is looked at.
const label = (person, text) => person.page.locator(".composer").getByLabel(text, { exact: true });
/// A menu. Its options would count as part of the label's text.
const pick = (person, name) => person.page.locator(".composer").getByRole("combobox", { name: new RegExp("^" + name) });
const tasks = async (person) => (await person.api("GET", "/tasks")).body.tasks;

/// Opens the form from the Digests page.
async function open(person) {
  await person.button("New scheduled question").press("Enter");
  await eventually("the keyboard is in the form", () => person.page.evaluate(() => document.activeElement.name === "name"));
}
const preview = async (person) => {
  await person.button("Show the next runs").click();
  await person.text("Nothing is saved or sent yet.").waitFor();
  return section(person, "Scheduled questions").locator("ol > li").allTextContents();
};
/// A home whose model has answered, and the page's own requests that change something.
async function ready(home, options) {
  const owner = await home.furnish(options);
  await owner.ask("Hello");
  await owner.text("Hello from the stand-in.").waitFor();
  const changes = [];
  owner.page.on("request", (request) => { if (request.method() !== "GET") changes.push(request.method() + " " + new URL(request.url()).pathname); });
  return { owner, changes };
}

workflow("A scheduled question is written, previewed and saved, and waits for approval", async (home) => {
  const { owner, changes } = await ready(home);
  const { page } = owner;
  await owner.goTo("Providers and models");
  await page.getByRole("checkbox", { name: /family[- ]small/i }).check();
  await eventually("both models are on", async () => (await owner.api("GET", "/models")).body.length === 2);
  await owner.addFile("Week.txt", "The picnic is on Friday.");
  changes.length = 0;
  await owner.goTo("Digests");
  await open(owner);

  // The model is chosen on purpose, and only one that has answered can be.
  const model = pick(owner, "Model");
  assert.equal(await model.evaluate((node) => node.selectedOptions[0].textContent), "Choose a model");
  const offered = await model.locator("option").evaluateAll((nodes) => nodes.map((node) => [node.textContent, node.disabled]));
  assert.deepEqual(offered, [["Choose a model", true], ["Family Large · Stand-in", false], ["Family Small · Stand-in (hasn’t answered here yet)", true]]);

  await label(owner, "Name").fill("Week ahead");
  await label(owner, "What to ask").fill("What is planned? <b>");
  await pick(owner, "Run").selectOption("weekly");
  await pick(owner, "Time zone").selectOption("UTC");
  await owner.button("Show the next runs").click();
  await owner.text("Choose at least one day.").waitFor();
  await page.getByRole("checkbox", { name: "Monday" }).check();
  await page.getByRole("checkbox", { name: "Thursday" }).check();
  await pick(owner, "How many weeks apart").selectOption("2");
  await label(owner, "Time").fill("07:30");
  const runs = await preview(owner);
  assert.equal(runs.length, 5);
  for (const run of runs) assert.match(run, /^(Mon|Thu), .* 7:30\sAM UTC/);
  await label(owner, "Time").fill("09:15");
  assert.equal(await section(owner, "Scheduled questions").locator("ol").count(), 0, "a change takes the old preview away");
  assert.deepEqual([...new Set(changes)], ["POST /api/tasks/preview"]);
  assert.deepEqual(await tasks(owner), [], "a preview saves nothing");
  assert.equal(home.provider.requests.length, 1, "a preview sends nothing");

  // A limit is needed, and one in money needs a price.
  const save = owner.button("Save question"), tokens = label(owner, "Most it may use in a month, in thousands of tokens");
  const refused = async (why) => { await save.click(); await page.getByText(why).waitFor(); assert.deepEqual(await tasks(owner), []); };
  changes.length = 0;
  await save.click();
  assert.equal(await model.evaluate((node) => node.validity.valueMissing), true);
  await model.selectOption({ label: "Family Large · Stand-in" });
  await save.click();
  for (const wrong of ["", "0", "-5", "2000000"]) {
    await tokens.fill(wrong);
    await save.click();
    assert.equal(await tokens.evaluate((node) => node.validity.valid), false, `“${wrong}” isn't a limit`);
  }
  assert.deepEqual(changes, [], "nothing is sent with a wrong limit");
  await tokens.fill("50");
  await label(owner, "Amount").fill("2.50");
  await refused("Enter an amount and its currency, or neither.");
  await label(owner, "Currency").fill("usd");
  await refused("its model has no price in that currency");
  const { providerID } = (await owner.api("GET", "/models")).body[0];
  assert.equal((await owner.api("PUT", `/admin/providers/${providerID}/rates`, { model: "family-large", rate: { currency: "USD", input: "1", output: "2", source: "Invented" } })).status, 200);
  await page.getByText("Files it may use").click();
  await page.locator(".composer").getByRole("checkbox", { name: /^Week/ }).check();
  await pick(owner, "If Home was off at that time").selectOption("latest");
  await label(owner, "What to ask").evaluate((node) => { if (node.value !== "What is planned? <b>") throw new Error("what was written is gone"); });

  // By keyboard.
  await save.press("Enter");
  await row(owner, "Week ahead").getByText("You haven’t approved it, so its runs are skipped.").waitFor();
  assert.equal(await label(owner, "What to ask").count(), 0, "the form is closed");
  await eventually("the keyboard goes on", () => page.evaluate(() => document.activeElement.textContent === "New scheduled question"));
  assert.match(await row(owner, "Week ahead").textContent(), /Every 2 weeks on Monday, Thursday at 9:15 AM.*Family Large · Stand-in, Week\.txt/);
  const [task] = await tasks(owner);
  assert.equal(task.prompt, "What is planned? <b>");
  assert.equal(task.approval, "missing");
  assert.equal(task.timing.missed, "latest");
  assert.deepEqual(task.budget, { tokens: 50000, money: { currency: "USD", amount: "2.50" } });
  assert.ok(!changes.some((change) => change.includes("approval")), "saving never approves");
  assert.equal(home.provider.requests.length, 1, "saving sends nothing");

  // A model that is turned off while the form is open.
  await open(owner);
  await label(owner, "Name").fill("Too late");
  await label(owner, "What to ask").fill("Anything new?");
  await pick(owner, "Model").selectOption({ label: "Family Large · Stand-in" });
  await label(owner, "Most it may use in a month, in thousands of tokens").fill("10");
  assert.equal((await owner.api("PUT", `/admin/providers/${providerID}/models`, { model: "family-large", enabled: false })).status, 200);
  await owner.button("Save question").click();
  await page.getByText("The model is turned off in this home, so nothing was sent.").waitFor();
  assert.equal(await label(owner, "What to ask").inputValue(), "Anything new?");
  assert.equal((await tasks(owner)).length, 1);
  await owner.button("Cancel").press("Enter");
  await owner.button("New scheduled question").waitFor();

  // A small phone.
  await page.setViewportSize({ width: 320, height: 640 });
  await owner.button("New scheduled question").click();
  await pick(owner, "Run").selectOption("weekly");
  await label(owner, "Currency").scrollIntoViewIfNeeded();
  assert.equal(await page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits");
  assert.ok((await label(owner, "Currency").boundingBox()).height >= 44);
}, { tasks: true });

workflow("Clock changes show in the preview, and digests stay as they were", async (home) => {
  const { owner } = await ready(home);
  const { page } = owner;
  await owner.addFile("List.txt", "- [ ] Water the plants");
  await owner.goTo("Digests");
  await open(owner);

  // The next change to summer time in New York is on the second Sunday of March.
  const now = new Date(), springOf = (year) => new Date(Date.UTC(year, 2, 8 + (7 - new Date(Date.UTC(year, 2, 8)).getUTCDay()) % 7));
  const spring = springOf(now.getUTCFullYear()) - now > 2 * 86400000 ? springOf(now.getUTCFullYear()) : springOf(now.getUTCFullYear() + 1);
  const on = (offset, time) => new Date(spring.getTime() + offset * 86400000).toISOString().slice(0, 10) + "T" + time;
  await pick(owner, "Run").selectOption("once");
  await pick(owner, "Time zone").selectOption("America/New_York");
  for (const [offset, zone] of [[-1, "EST"], [1, "EDT"]]) {
    await label(owner, "Date and time").fill(on(offset, "02:30"));
    const [run] = await preview(owner);
    // WebKit writes "at" where Chromium writes a comma.
    assert.match(run, new RegExp(`(,| at) 2:30\\sAM ${zone}`));
  }
  await label(owner, "Date and time").fill(on(0, "02:30"));
  await owner.button("Show the next runs").click();
  await owner.text("Clocks go forward then, so that time doesn’t exist.").waitFor();
  assert.equal(await section(owner, "Scheduled questions").locator("ol").count(), 0);

  // A month without a 31st, and a day that isn't one.
  await pick(owner, "Run").selectOption("monthly");
  await label(owner, "Day of the month").fill("32");
  await owner.button("Show the next runs").click();
  assert.equal(await label(owner, "Day of the month").evaluate((node) => node.validity.valid), false);
  await label(owner, "Day of the month").fill("31");
  const runs = await preview(owner);
  assert.equal(new Set(runs.map((run) => run.match(/([A-Z][a-z]{2}) \d+, \d{4}/)[1])).size, 5, "one in every month: " + runs.join(" | "));
  assert.deepEqual(await tasks(owner), []);
  await owner.button("Cancel").click();

  await page.getByLabel("Name", { exact: true }).fill("Chores");
  await page.getByRole("checkbox", { name: /^List/ }).check();
  await owner.button("Save digest").click();
  await owner.button("Run now").click();
  await owner.text("Water the plants").waitFor();
}, { tasks: true });

workflow("A home that can't ask by itself offers no form for it", async (home) => {
  const owner = await home.furnish();
  await owner.goTo("Digests");
  await owner.page.getByRole("heading", { name: "New digest" }).waitFor();
  assert.equal(await owner.button("New scheduled question").count(), 0);
  const { body: [model] } = await owner.api("GET", "/models");
  const { status } = await owner.api("POST", "/tasks", { name: "No", prompt: "No", provider: model.providerID, model: model.model, limit: { tokens: 1000 }, when: { frequency: "daily", hour: 8, minute: 0, zone: "UTC" } });
  assert.equal(status, 409);
});

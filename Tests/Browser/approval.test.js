const { assert, eventually, workflow } = require("./helper");

const row = (person, name) => person.page.locator("section", { has: person.page.getByRole("heading", { name: "Scheduled questions", exact: true }) }).getByRole("listitem").filter({ hasText: name });
const tasks = async (person) => (await person.api("GET", "/tasks")).body.tasks;
const task = async (person, name) => (await tasks(person)).find((each) => each.name === name);
const daily = { frequency: "daily", hour: 8, minute: 0, zone: "UTC" };
/// What the review says for one of its lines.
const said = (person, name) => person.page.locator(".review dt", { hasText: name }).locator("xpath=following-sibling::dd[1]").textContent();

/// Questions that are already there, made without the page.
async function seed(home) {
  const owner = await home.furnish();
  await owner.ask("Hello");
  await owner.text("Hello from the stand-in.").waitFor();
  const { chat } = await owner.savedChat();
  const fact = async (text, id) => assert.equal((await owner.api(id ? "PUT" : "POST", "/facts" + (id ? "/" + id : ""), { title: "Picnic", text, shared: false })).status, 200);
  await fact("The picnic is on Friday.");
  const { entry } = (await owner.api("GET", "/files")).body.files.find((file) => file.entry.title === "Picnic");
  const add = async (name, prompt, more = {}) => {
    const { status, body } = await owner.api("POST", "/tasks", { name, prompt, provider: chat.providerID, model: chat.model, files: [], limit: { tokens: 50_000 }, when: daily, ...more });
    assert.equal(status, 200, JSON.stringify(body));
  };
  return { owner, add, file: entry.id, correct: (text) => fact(text, entry.id) };
}

workflow("A scheduled question is reviewed, approved and taken back", async (home) => {
  const { owner, add, file, correct } = await seed(home);
  const { page } = owner;
  const kim = await home.member(owner);
  const prompt = "When is the picnic?  <b>\nAnd who cooks?";
  await add("Picnic plan", prompt, { files: [file], when: { frequency: "weekly", weekdays: [2, 5], weeks: 2, hour: 7, minute: 30, zone: "America/New_York", missed: "skip" } });
  await owner.goTo("Digests");
  const plan = row(owner, "Picnic plan");
  await plan.getByText("You haven’t approved it, so its runs are skipped.").waitFor();

  // Everything it covers is there before the button that approves it.
  await plan.getByRole("button", { name: "Review and approve Picnic plan" }).press("Enter");
  await eventually("the keyboard is at the top of the review", () => page.evaluate(() => document.activeElement.textContent === "What you would approve"));
  assert.equal(await said(owner, "Question"), prompt);
  assert.match(await said(owner, "Provider and model"), /^Stand-in, Family Large.*family-large$/);
  assert.equal(await said(owner, "Files"), "Picnic");
  assert.match(await said(owner, "When"), /Every 2 weeks on Monday, Thursday at 7:30\sAM.*Time zone: America\/New_York.*Next: /);
  assert.equal(await said(owner, "If Home was off"), "It’s skipped.");
  assert.equal(await said(owner, "Most in a month"), "50,000 tokens. No limit in money");
  assert.equal(await said(owner, "Approval now"), "None");
  const { scope } = await task(owner, "Picnic plan");
  assert.ok((await said(owner, "Code for this exact version")).startsWith(scope.slice(0, 12)));

  // Opening, waiting and leaving approve nothing.
  await page.waitForResponse("**/api/tasks", { timeout: 15_000 });
  await page.locator(".review").waitFor();
  await owner.button("Cancel", plan).press("Enter");
  await eventually("the keyboard is back", () => page.evaluate(() => "review" in document.activeElement.dataset));
  assert.equal((await task(owner, "Picnic plan")).approval, "missing");

  await owner.button(/^Review and approve/, plan).click();
  const days = page.getByLabel("Approve for how many days, 1 to 90");
  for (const wrong of ["0", "91", ""]) {
    await days.fill(wrong);
    await owner.text("Enter 1 to 90 days.").waitFor();
    await owner.button("Approve exactly this").click();
  }
  assert.equal((await task(owner, "Picnic plan")).approval, "missing");
  await days.fill("7");
  await owner.button("Approve exactly this").press("Enter");
  await plan.getByText(/^You approved it until /).waitFor();
  await eventually("the keyboard goes on from the row", () => plan.evaluate((node) => node.contains(document.activeElement)));
  await owner.text("Question approved.").waitFor();
  const given = await task(owner, "Picnic plan");
  assert.equal(given.approval, "given");
  assert.ok(Math.abs(new Date(given.approvedUntil) - Date.now() - 7 * 86400000) < 60_000, "for seven days");
  assert.equal(await plan.getByText(/approved it, so its runs/).count(), 0);

  await owner.pressTwice("Take back the approval", "Take it back?", plan);
  await plan.getByText("You haven’t approved it, so its runs are skipped.").waitFor();
  assert.equal((await task(owner, "Picnic plan")).approval, "missing");

  // The fact changes while its review is open. What was seen isn't approved, and neither is the new version by itself.
  await owner.button(/^Review and approve/, plan).click();
  await correct("The picnic is on Sunday.");
  await owner.button("Approve exactly this").click();
  await plan.getByText("changed while you were reviewing it, so nothing was approved.").waitFor();
  const changed = await task(owner, "Picnic plan");
  assert.equal(changed.approval, "missing");
  assert.notEqual(changed.scope, scope);
  assert.ok((await said(owner, "Code for this exact version")).startsWith(changed.scope.slice(0, 12)), "the new version is shown");
  assert.equal((await owner.api("POST", `/tasks/${changed.id}/approval`, { scope, days: 7 })).status, 409, "the old one is refused");
  await owner.button("Approve exactly this").click();
  await plan.getByText(/^You approved it until /).waitFor();

  // A later change ends it.
  await correct("The picnic is off.");
  await owner.goTo("Your account");
  await owner.goTo("Digests");
  await plan.getByText("It or one of its files changed after you approved it, so its runs are skipped.").waitFor();

  // Stopping and starting again isn't an approval.
  await owner.button("Stop", plan).click();
  await owner.button("Start again", plan).click();
  await owner.button("Stop", plan).waitFor();
  assert.equal((await task(owner, "Picnic plan")).approval, "changed");

  // Without its file it can't be approved.
  assert.equal((await owner.api("DELETE", "/files/" + file)).status, 200);
  await owner.goTo("Your account");
  await owner.goTo("Digests");
  await plan.getByText("A file it asks about was removed, so it can’t be approved.").waitFor();
  assert.equal(await plan.getByRole("button", { name: /^Review/ }).count(), 0);

  // Nobody else can see it or approve it.
  await kim.goTo("Digests");
  await kim.text("No questions are scheduled.").waitFor();
  assert.equal((await kim.api("POST", `/tasks/${changed.id}/approval`, { scope: changed.scope, days: 7 })).status, 404);
  assert.equal(home.provider.requests.length, 1, "none of this sent anything");
}, { tasks: true });

workflow("An approval that has ended says so, and the review fits a small phone", async (home) => {
  const { owner, add } = await seed(home);
  const { page } = owner;
  const long = "Averylongwordwithoutanyspaces".repeat(8);
  await add("Morning", "Good morning. " + long, { limit: { tokens: 1000 } });
  const { id, scope } = await task(owner, "Morning");
  assert.equal((await owner.api("POST", `/tasks/${id}/approval`, { scope, days: 1 })).status, 200);
  // The server's own tests wait a day by its clock. Here only what the page is told changes.
  let ended = true;
  await page.route("**/api/tasks", async (route) => {
    const response = await route.fetch(), body = await response.json();
    if (ended) for (const each of body.tasks) Object.assign(each, { approval: "expired", approvedUntil: "2026-01-05T08:00:00Z" });
    await route.fulfill({ response, json: body });
  });
  await page.setViewportSize({ width: 320, height: 640 });
  await owner.goTo("Digests");
  const morning = row(owner, "Morning");
  await morning.getByText("Your approval has ended, so its runs are skipped.").waitFor();
  assert.equal(await morning.getByText(/You approved it until/).count(), 0);
  await owner.button(/^Review and approve/, morning).click();
  assert.match(await said(owner, "Approval now"), /^Ended Mon, Jan 5/);
  await owner.button("Approve exactly this").scrollIntoViewIfNeeded();
  assert.equal(await page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits");
  ended = false;
  await owner.button("Approve exactly this").click();
  await morning.getByText(/^You approved it until /).waitFor();
  assert.equal((await task(owner, "Morning")).approval, "given");
}, { tasks: true });

workflow("A home that can't ask by itself approves nothing, and still takes approvals back", async (home) => {
  const { owner, add } = await seed(home);
  await add("Morning", "Good morning");
  const { id, scope } = await task(owner, "Morning");
  assert.equal((await owner.api("POST", `/tasks/${id}/approval`, { scope, days: 30 })).status, 200);

  // The same data in a home as both apps start it.
  await home.server.kill();
  home.server.extras = [];
  await home.server.start();
  await owner.reload();
  await owner.goTo("Digests");
  const morning = row(owner, "Morning");
  await owner.text("Home can’t ask questions by itself in this version, so nothing runs.").waitFor();
  assert.equal(await morning.getByRole("button", { name: /^Review/ }).count(), 0);
  await owner.pressTwice("Take back the approval", "Take it back?", morning);
  await eventually("it's taken back", async () => (await task(owner, "Morning")).approval === "missing");
  assert.equal((await owner.api("POST", `/tasks/${id}/approval`, { scope, days: 30 })).status, 409);
  assert.equal((await task(owner, "Morning")).approval, "missing");
  assert.equal(home.provider.requests.length, 1);
}, { tasks: true });

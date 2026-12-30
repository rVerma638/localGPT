const fs = require("node:fs");
const { ENGINE, KEY, assert, workflow } = require("./helper");

const line = (person, name) => person.page.locator("section", { has: person.page.getByRole("heading", { name: "At a glance", exact: true }) }).getByRole("listitem").filter({ hasText: name });

async function openReport(person) {
  await person.goTo("Usage and activity");
  await person.button("Make a health report").press("Enter");
  await person.page.getByRole("heading", { level: 1, name: "Health report" }).waitFor();
}

workflow("The owner reads the health report first, and saves exactly those words", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  // Names, files, facts and chats that must not show up in it.
  await home.member(owner);
  await owner.addFile("Diary.txt", "The otter sleeps at noon.");
  await owner.ask("Where is the otter?");
  await owner.text("Hello from the stand-in.").waitFor();
  const asked = home.provider.requests.length, elsewhere = [];
  page.on("request", (request) => { if (!request.url().startsWith(home.server.origin) && !request.url().startsWith("blob:")) elsewhere.push(request.url()); });

  await openReport(owner);
  const report = page.getByRole("group", { name: "The whole report" }), shown = await report.textContent();
  assert.match(shown, /^localGPT Home diagnostics\nMade: /);
  for (const secret of ["Sam", "Kim", "otter", "Diary", "Family Large", "family-large", "Stand-in", home.provider.address, home.server.folder, KEY]) assert.ok(!shown.includes(secret), secret);
  await line(owner, "Providers").getByText("Fine").waitFor();
  await line(owner, "Backup").getByText("Needs a look").waitFor();
  await line(owner, "Backup").getByText("No backup has been downloaded yet").waitFor();

  // By keyboard. The words come before the button that saves them.
  assert.ok(await page.evaluate(() => {
    const save = [...document.querySelectorAll("button")].find((button) => button.textContent === "Save this report");
    return Boolean(document.querySelector(".report").compareDocumentPosition(save) & Node.DOCUMENT_POSITION_FOLLOWING);
  }), "the report is read before it is saved");
  const save = async () => {
    const [file] = await Promise.all([page.waitForEvent("download"), owner.button("Save this report").press("Enter")]);
    assert.match(file.suggestedFilename(), /^localGPT Home health \d{4}-\d\d-\d\d\.txt$/);
    return fs.readFileSync(await file.path(), "utf8");
  };
  assert.equal(await save(), shown);

  // What Home does meanwhile changes neither the page nor the file. A new report does.
  await owner.api("POST", "/facts", { title: "Tea", text: "Green", shared: false });
  assert.equal(await save(), shown);
  await page.waitForTimeout(1100);
  await owner.button("Make a new one").press("Enter");
  await page.waitForFunction((old) => document.querySelector(".report").textContent !== old, shown);
  const next = await report.textContent();
  assert.notEqual(next.match(/Made: (.*)/)[1], shown.match(/Made: (.*)/)[1]);
  assert.equal(await save(), next);
  assert.equal(await page.evaluate(() => document.activeElement.textContent), "Save this report");

  await page.setViewportSize({ width: 320, height: 640 });
  assert.equal(await page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits a small phone");
  assert.equal(home.provider.requests.length, asked, "no provider was asked");
  assert.deepEqual(elsewhere, [], "nothing went anywhere else in " + ENGINE);
  assert.ok(!JSON.stringify((await owner.api("GET", "/admin/activity")).body).includes("iagnos"), "it leaves no trace");
});

workflow("Only the owner can make a health report", async (home) => {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  assert.equal((await kim.api("GET", "/diagnostics")).status, 403);
  await owner.goTo("People");
  await owner.button("Make admin", owner.personRow("Kim")).click();
  await owner.button("Make member", owner.personRow("Kim")).waitFor();
  await kim.reload();
  await kim.goTo("Usage and activity");
  await kim.page.getByRole("heading", { name: "Activity", exact: true }).waitFor();
  assert.equal(await kim.page.getByText(/health report/i).count(), 0);
  assert.equal((await kim.api("GET", "/diagnostics")).status, 403);
});

workflow("The health report says in plain words what needs a look", async (home) => {
  const owner = await home.furnish();
  const { body } = await owner.api("GET", "/diagnostics");
  // States that a test can't bring about in time. The words of the whole report stay the server's.
  Object.assign(body.report.storage, { space: "low" });
  Object.assign(body.report.backup, { freshness: "old" });
  Object.assign(body.report.scheduler, { state: "stalled", failed: 1, overdue: 2, runsWithProblem: 3 });
  body.report.providers.push({ ...body.report.providers[0], problem: "key" });
  await owner.page.route("**/api/diagnostics", (route) => route.fulfill({ json: body }));
  await openReport(owner);
  await line(owner, "Space on the Mac").getByText("Less than 5 GB is free").waitFor();
  await line(owner, "Providers").getByText("Provider 2 turned its key down last time").waitFor();
  await line(owner, "Backup").getByText("The last one is more than a month old").waitFor();
  await line(owner, "Digests").getByText("Home stopped looking for due digests. 1 schedule stopped by a problem. 2 overdue. 3 runs with a problem in the last week").waitFor();
  assert.equal(await owner.page.locator(".badge.bad").count(), 4);

  // Without an answer there is nothing to save, and the last report stays.
  await owner.page.unrouteAll({ behavior: "wait" });
  await home.server.kill();
  await owner.button("Make a new one").click();
  await owner.text("isn’t answering").waitFor();
  assert.equal(await owner.page.locator(".report").textContent(), body.text);
});

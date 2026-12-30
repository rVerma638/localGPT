// Bringing things over from localGPT.app, and taking over its schedule. The data is DesktopSample's, all invented.
const fs = require("node:fs");
const path = require("node:path");
const { assert, eventually, workflow } = require("./helper");

const focused = (page) => page.evaluate(() => document.activeElement.textContent);
const table = (person) => person.page.getByRole("table").getByRole("row").evaluateAll((rows) => rows.map((row) => [...row.children].map((cell) => cell.textContent)));
const group = (person, name) => person.page.locator("details.group", { has: person.page.locator("summary", { hasText: name }) });
const fits = (page) => page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth <= node.clientWidth; });

/// Every file of localGPT.app, to see that nothing in it changed.
function contents(home) {
  const folder = path.join(home.server.folder, "desktop-app");
  return fs.readdirSync(folder, { recursive: true }).filter((name) => fs.statSync(path.join(folder, name)).isFile()).sort()
    .map((name) => [name, fs.readFileSync(path.join(folder, name)).toString("base64")]);
}

async function openImport(owner) {
  await owner.goTo("Backup");
  await owner.button("Choose what to bring over").click();
  await owner.heading("2. Choose what to bring over").waitFor();
}

workflow("The owner chooses what comes over from localGPT.app, and doing it again adds nothing twice", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  const before = contents(home), standard = (await owner.api("GET", "/admin/instructions")).body.text;
  await openImport(owner);
  await owner.text("No backup has been downloaded yet.").waitFor();
  for (const line of ["Chats: 4 of 4 chosen", "Files: 2 of 2 chosen", "Facts: 1 of 1 chosen", "Digests: 1 of 1 chosen"]) await owner.text(line).waitFor();
  assert.equal(await page.getByLabel("Shared instructions").isChecked(), false, "what applies to everyone has to be asked for");
  await owner.text("Answer like a lighthouse keeper.").waitFor();

  // Only one chat, by keyboard. Its file isn't chosen, and the page says that it comes along.
  for (const name of ["Chats", "Files", "Facts", "Digests"]) {
    await group(owner, name).locator("summary").press("Enter");
    await owner.button("Choose none", group(owner, name)).press("Enter");
    await owner.text(name + ": 0 of").waitFor();
  }
  await owner.button("Bring over…").press("Enter");
  await owner.text("Choose something to bring over.").waitFor();
  await page.getByLabel("A third question").press("Space");
  await owner.text("Chats: 1 of 4 chosen").waitFor();
  await owner.button("Bring over…").press("Enter");
  await owner.heading("Copy this into your account?").waitFor();
  assert.equal(await focused(page), "Copy this into your account?");
  await owner.text("1 chat.").waitFor();
  await owner.text("come along, even if they aren’t chosen").waitFor();
  await owner.text("This can’t be undone in one step.").waitFor();
  await page.keyboard.press("Escape");
  assert.equal(await focused(page), "Bring over…");
  // Another choice takes the question back, so a yes is always for what is shown.
  await owner.button("Bring over…").press("Enter");
  await page.getByLabel("Pack the blue kayak").press("Space");
  await owner.heading("Copy this into your account?").waitFor({ state: "detached" });
  await page.getByLabel("Pack the blue kayak").press("Space");
  assert.deepEqual((await owner.api("GET", "/chats")).body, [], "nothing came before the yes");
  await owner.button("Bring over…").press("Enter");
  await owner.button("Bring these over").press("Enter");
  await owner.heading("Brought over").waitFor();
  assert.equal(await focused(page), "Brought over");
  assert.deepEqual(await table(owner), [["What", "Chosen", "Added", "Here already"], ["Chats", "1", "1", "0"], ["Files", "1", "1", "0"]]);
  await owner.button("A third question", owner.chatList).waitFor();

  // Everything, on a small phone.
  await owner.button("Choose again").click();
  await owner.text("Chats: 4 of 4 chosen").waitFor();
  await page.setViewportSize({ width: 320, height: 640 });
  assert.ok(await fits(page));
  await owner.button("Bring over…").click();
  await owner.text("4 chats, 2 files, 1 fact, 1 digest.").waitFor();
  assert.ok(await fits(page));
  await owner.button("Bring these over").click();
  await owner.heading("Brought over").waitFor();
  assert.deepEqual((await table(owner)).slice(1), [["Chats", "4", "3", "1"], ["Files", "2", "0", "2"], ["Facts", "1", "1", "0"],
    ["Digests", "1", "1", "0"], ["Schedules", "1", "1", "0"], ["Digest results", "1", "1", "0"]]);
  await owner.text("4 chats can be read but not continued").waitFor();
  await owner.text("1 schedule is paused here").waitFor();
  assert.ok(await fits(page));
  await owner.button("Choose again").click();
  await owner.button("Bring over…").click();
  await owner.button("Bring these over").click();
  await owner.heading("Everything was here already").waitFor();
  assert.ok((await table(owner)).slice(1).every(([, chosen, added, here]) => added === "0" && here === chosen));
  assert.equal((await owner.api("GET", "/chats")).body.length, 4);
  assert.equal((await owner.api("GET", "/admin/instructions")).body.text, standard, "nobody asked for the instructions");

  // Shared instructions only after they were asked for.
  await owner.button("Choose again").click();
  await page.getByLabel("Shared instructions").check();
  await owner.button("Bring over…").click();
  await owner.text("Everyone’s chats use the shared instructions").waitFor();
  await owner.button("Bring these over").click();
  await owner.text("Everyone’s chats use the shared instructions from localGPT.app now.").waitFor();
  assert.equal((await owner.api("GET", "/admin/instructions")).body.text, "Answer like a lighthouse keeper.");

  // What came over reads like any chat, and nothing was ever sent.
  await page.setViewportSize({ width: 1200, height: 800 });
  await owner.openChat("Pack the blue kayak");
  await owner.text("The kayak is packed.").waitFor();
  assert.deepEqual(contents(home), before, "localGPT.app is as it was");
  assert.equal(home.provider.requests.length, 0);
}, { desktop: true });

workflow("A failure while bringing things over says how to complete it, and only the owner is offered any of it", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  const kim = await home.member(owner);
  await kim.goTo("Your account");
  assert.equal(await kim.page.getByText("localGPT.app").count(), 0);
  for (const where of ["contents", "import"]) assert.equal((await kim.api("POST", "/migration/" + where, {})).status, 403);
  await openImport(owner);
  // Someone goes on to another page meanwhile. It still says when it's done, and the chats are in the list.
  let release;
  const held = new Promise((done) => { release = done; });
  await page.route("**/api/migration/import", async (route) => { await held; await route.continue(); });
  for (const name of ["Chats", "Files", "Facts", "Digests"]) {
    await group(owner, name).locator("summary").click();
    await owner.button("Choose none", group(owner, name)).click();
  }
  await page.getByLabel("A second question").check();
  await owner.button("Bring over…").click();
  await owner.button("Bring these over").click();
  await owner.goTo("Files and facts");
  release();
  await owner.text("What you chose from localGPT.app is here now.").waitFor();
  await owner.button("A second question", owner.chatList).waitFor();
  await page.unroute("**/api/migration/import");
  await openImport(owner);

  // The answer is lost, not the import.
  await page.route("**/api/migration/import", async (route) => { await route.fetch(); await route.abort(); });
  await owner.button("Bring over…").click();
  await owner.button("Bring these over").click();
  await owner.alert.filter({ hasText: "Bring it over again to complete it. Nothing is added twice." }).waitFor();
  await page.unroute("**/api/migration/import");
  await owner.button("Bring these over").click();
  await owner.heading("Everything was here already").waitFor();
  assert.deepEqual((await kim.api("GET", "/chats")).body, [], "nobody else sees it");
  assert.deepEqual((await kim.api("GET", "/files")).body.files, []);

  // localGPT.app's data can't be read any more.
  fs.writeFileSync(path.join(home.server.folder, "desktop-app", "history.v1.enc"), "not a history");
  await owner.button("Choose again").click();
  await owner.button("Try again").waitFor();
  assert.equal((await owner.api("GET", "/chats")).body.length, 4);
}, { desktop: true });

workflow("A schedule stays paused until the owner takes it over, and an unclear answer changes nothing", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await openImport(owner);
  await owner.button("Bring over…").click();
  await owner.button("Bring these over").click();
  await owner.button("Go to Digests").click();
  const row = page.getByRole("listitem").filter({ hasText: "localGPT.app may still run it" });
  await row.waitFor();
  assert.equal(await owner.button("Start again").count(), 0);
  const schedule = async () => (await owner.api("GET", "/digests")).body.schedules[0];
  const { id } = await schedule();
  assert.equal((await owner.api("PATCH", "/schedules/" + id, { active: true })).status, 409);

  // Nothing shows whether the app still runs it.
  const before = contents(home);
  await owner.button("Take over…").press("Enter");
  assert.equal(await focused(page), "Take it over from localGPT.app?");
  await owner.text("stops this schedule for good").waitFor();
  await page.keyboard.press("Escape");
  assert.equal(await focused(page), "Take over…");
  await page.setViewportSize({ width: 320, height: 640 });
  await owner.button("Take over…").click();
  assert.ok(await fits(page));
  // The question is still there after the page looked again by itself.
  await page.waitForResponse((answer) => answer.url().endsWith("/api/digests"), { timeout: 8000 }).catch(() => {});
  await owner.button("Stop it there, run it here").click();
  await owner.alert.filter({ hasText: "Open localGPT.app, stop the schedule there, then try again." }).waitFor();
  assert.deepEqual(contents(home), before, "nothing changed there");
  assert.deepEqual([(await schedule()).state, (await schedule()).awaitsHandoff], ["paused", true]);

  // The owner stopped it there, which leaves these two files.
  const folder = path.join(home.server.folder, "desktop-app", "Digests"), [ticket] = fs.readdirSync(folder);
  for (const name of ["control", "stopped"]) fs.writeFileSync(path.join(folder, ticket, name), "");
  await owner.button("Stop it there, run it here").press("Enter");
  await owner.text(/^Home runs it now\. Next: /).waitFor();
  await eventually("the schedule is Home's", async () => { const found = await schedule(); return found.state === "active" && !found.awaitsHandoff && found.next; });
  await row.waitFor({ state: "detached" });
  await owner.button("Stop", page.getByRole("listitem").filter({ hasText: "Next: " })).waitFor();
  assert.equal(home.provider.requests.length, 0);
}, { desktop: true });

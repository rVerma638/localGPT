// The Requests page (#177), on the server of #175 and #176. Made-up people, a made-up dripping tap, and no provider
// asked about any of it.
const { assert, eventually, workflow } = require("./helper");

const TAP = "Kitchen tap dripping again", NOTE = "In meetings until three";
const mine = (person, title = TAP) => person.page.locator("[data-row^=request-]").filter({ has: person.page.getByRole("heading", { name: title }) });
const theirs = (person, title = TAP) => person.page.locator("[data-row^=shared-]").filter({ has: person.page.getByRole("heading", { name: title }) });

async function turnOnRequests(owner) {
  await owner.goTo("Features");
  await owner.pressTwice("Turn on", "Turn on for this home?", owner.page.locator('[data-row="requests"]'));
  await owner.text("Requests are on.").waitFor();
}

async function report(person, title = TAP, note = NOTE) {
  await person.goTo("Requests");
  await person.page.getByLabel("What needs looking after").fill(title);
  await person.page.getByLabel("Next step", { exact: true }).fill("Look at the washer under the sink");
  if (note) await person.page.getByLabel("Private note, only for you").fill(note);
  await person.button("Add request").click();
  await mine(person, title).waitFor();
}

workflow("Kim reports a drip, shares it with Sam, Sam takes it on, and only Kim says it is fixed", async (home) => {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  // Invited by address, because inviting twice from People draws that page again under the second invitation.
  const alex = await home.person("Alex");
  const { body: { link } } = await owner.api("POST", "/admin/people", { name: "Alex", role: "member" });
  await alex.join(`${home.server.origin}/#join=${link}`);
  assert.equal(await kim.button("Requests").isVisible(), false, "off at first");
  await turnOnRequests(owner);
  await kim.lookAgain();
  await kim.button("Requests").waitFor();
  const asked = home.provider.requests.length;

  await report(kim);
  assert.ok(!(await kim.page.title()).includes("tap") && !kim.page.url().includes("tap"), "no private words in the title or address");
  // Back after closing the tab: the same request.
  await kim.reload();
  await kim.goTo("Requests");
  await mine(kim).getByText("You have the next step.").waitFor();
  assert.equal(await mine(kim).count(), 1);

  // Kim sees exactly what Sam would see before anything is shared.
  await kim.button("Share", mine(kim)).click();
  await mine(kim).getByLabel("Share with").selectOption({ label: "Sam" });
  await mine(kim).getByLabel("Next step").check();
  await mine(kim).getByLabel("Ask them to take it on").check();
  await kim.button("Preview", mine(kim)).click();
  const preview = mine(kim).locator(".plugin-preview");
  await preview.getByRole("heading", { name: "Sam will see exactly this" }).waitFor();
  assert.deepEqual(await preview.locator("dd").allTextContents(), [TAP, "Look at the washer under the sink"]);
  assert.equal((await owner.api("GET", "/shared")).body.length, 0, "nothing shared by a preview");
  await kim.button("Share with Sam", mine(kim)).click();
  await mine(kim).getByText("Sam sees what it is, next step, asked to take it on").waitFor();

  // Sam gets the decision, without Kim's note.
  await owner.goTo("Requests");
  await theirs(owner).getByText("Kim asks you to take this on.", { exact: false }).waitFor();
  assert.ok(!(await owner.page.locator("main").textContent()).includes(NOTE));
  await owner.button("Take it on", theirs(owner)).click();
  await theirs(owner).getByText("You took this on.").waitFor();
  await kim.goTo("Requests");
  await mine(kim).getByText("Sam has the next step.", { exact: false }).waitFor();

  // Sam says it's fixed. It waits for Kim, who says it isn't, then that it is.
  await owner.button("Say it’s fixed", theirs(owner)).click();
  await owner.page.getByRole("dialog").getByLabel("In a few words").fill("Replaced the washer.");
  await owner.button("Save", owner.page.getByRole("dialog")).click();
  await owner.page.getByRole("dialog").waitFor({ state: "detached" });
  await kim.goTo("Requests");
  await mine(kim).getByText("Waiting for you to check the fix").waitFor();
  await kim.button("Still broken", mine(kim)).click();
  await kim.page.getByRole("dialog").getByLabel("In a few words").fill("Still dripping.");
  await kim.button("Save", kim.page.getByRole("dialog")).click();
  await mine(kim).getByText("Open", { exact: true }).waitFor();
  await owner.button("Say it’s fixed", theirs(owner)).click();
  await owner.page.getByRole("dialog").getByLabel("In a few words").fill("Tightened the valve.");
  await owner.button("Save", owner.page.getByRole("dialog")).click();
  await owner.page.getByRole("dialog").waitFor({ state: "detached" });
  await kim.goTo("Requests");
  await kim.button("It’s fixed", mine(kim)).click();
  await mine(kim).getByText("Fixed", { exact: true }).waitFor();

  // A third adult sees no title, no count and nothing shared.
  await alex.lookAgain();
  await alex.goTo("Requests");
  await alex.text("Nothing yet.", { exact: false }).waitFor();
  await alex.text("Nothing has been shared with you.").waitFor();
  assert.ok(!(await alex.page.locator("body").textContent()).includes("tap"));
  assert.equal(home.provider.requests.length, asked, "no provider was asked");
});

workflow("A second tab is told that the request changed, and a withdrawn share disappears", async (home) => {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  await owner.api("PUT", "/admin/features", { requests: true });
  await kim.lookAgain();
  await report(kim, TAP, "");
  const other = await home.person("Kim");
  await other.signIn();
  await other.button("Sign out Kim").waitFor();
  await other.goTo("Requests");
  await mine(other).waitFor();

  // The first tab changes it. The second, still showing the old one, can't overwrite that.
  const { body: [request] } = await kim.api("GET", "/requests");
  assert.equal((await kim.api("PATCH", "/requests/" + request.id, { version: request.version, nextStep: "Buy a washer" })).status, 200);
  await other.pressTwice("Cancel request", "Cancel it?", mine(other));
  await mine(other).getByText("changed since you opened it", { exact: false }).waitFor();
  await other.button("Show the latest", mine(other)).click();
  await mine(other).getByText("Buy a washer", { exact: false }).waitFor();

  // Shared, then withdrawn: Sam finds nothing, and a late answer changes nothing.
  await kim.goTo("Requests");
  await kim.button("Share", mine(kim)).click();
  await mine(kim).getByLabel("Ask them to take it on").check();
  await kim.button("Preview", mine(kim)).click();
  await kim.button("Share with Sam", mine(kim)).click();
  await owner.goTo("Requests");
  await theirs(owner).waitFor();
  const { body: [share] } = await owner.api("GET", "/shared");
  await kim.pressTwice("Withdraw", "Withdraw it?", mine(kim));
  await kim.text("Sam no longer sees it.").waitFor();
  await owner.lookAgain();
  await eventually("the share is gone from Sam’s page", async () => (await theirs(owner).count()) === 0);
  assert.equal((await owner.api("POST", `/shared/${share.id}/answer`, { accept: true })).status, 404);
  await mine(kim).getByText("You have the next step.").waitFor();
});

workflow("The Requests page works by keyboard on a 320-pixel screen", async (home) => {
  const owner = await home.furnish();
  await owner.api("PUT", "/admin/features", { requests: true });
  await owner.lookAgain();
  await owner.goTo("Requests");
  await owner.page.setViewportSize({ width: 320, height: 640 });
  await owner.page.getByLabel("What needs looking after").fill("Porch light flickers");
  await owner.page.getByLabel("What needs looking after").press("Enter");
  await mine(owner, "Porch light flickers").waitFor();
  await eventually("nothing scrolls sideways", () => owner.page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth <= 1; }));
  await mine(owner, "Porch light flickers").getByText("What happened").click();
  await mine(owner, "Porch light flickers").getByText("Reported by Sam", { exact: false }).waitFor();
});

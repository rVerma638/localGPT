const { assert, eventually, workflow } = require("./helper");

const section = (person, name) => person.page.locator("section", { has: person.page.getByRole("heading", { name, exact: true }) });
const row = (person, part, name) => section(person, part).getByRole("listitem").filter({ hasText: name });

workflow("Scheduled questions show what ran, what was skipped and what failed", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  const kim = await home.member(owner);
  // A model has to have answered before it can be scheduled.
  await owner.ask("Hello");
  await owner.text("Hello from the stand-in.").waitFor();
  const { chat } = await owner.savedChat();
  await owner.addFile("Week.txt", "The picnic is on Friday.");
  const [{ entry: file }] = (await owner.api("GET", "/files")).body.files.filter(({ entry }) => entry.title === "Week.txt");

  await owner.goTo("Digests");
  await owner.text("No questions are scheduled.").waitFor();
  const soon = Date.now() / 1000 + 8;
  const add = async (name, prompt, when, files = []) => {
    const { status, body } = await owner.api("POST", "/tasks", { name, prompt, provider: chat.providerID, model: chat.model, files, limit: { tokens: 1_000_000 }, when: { zone: "UTC", ...when } });
    assert.equal(status, 200, JSON.stringify(body));
    if (name === "Rent") return;
    // At once, because a slow Mac could reach the time of the first run otherwise.
    const { id, scope } = body.tasks.find((task) => task.name === name);
    assert.equal((await owner.api("POST", `/tasks/${id}/approval`, { scope, days: 30 })).status, 200);
  };
  const once = { frequency: "once", at: soon };
  await add("Morning news", "What is on today? <b>", once);
  await add("Cut off", "[cut] Tell me", once);
  await add("Picnic", "When is the picnic?", once, [file.id]);
  assert.equal((await owner.api("DELETE", "/files/" + file.id)).status, 200);
  await add("Every morning", "Good morning", { frequency: "daily", hour: 8, minute: 0 });
  await add("Bins", "Which bins go out?", { frequency: "weekly", weekdays: [2, 5], weeks: 2, hour: 7, minute: 30 });
  await add("Rent", "Is the rent paid?", { frequency: "monthly", day: 31, hour: 9, minute: 0 });
  await row(owner, "Scheduled questions", "Rent").getByText("You haven’t approved it, so its runs are skipped.").waitFor();

  // The page follows along by itself. What is being read stays as it is.
  await row(owner, "Question history", "Morning news").getByText("Completed").waitFor({ timeout: 30_000 });
  await row(owner, "Question history", "Cut off").getByText("Failed").waitFor({ timeout: 20_000 });
  const skipped = row(owner, "Question history", "Picnic");
  await skipped.getByText("Skipped").waitFor();
  assert.match(await skipped.textContent(), /Family Large · Stand-in, 1 file removed/);
  assert.deepEqual(await skipped.getByRole("button").allTextContents(), ["Try again"], "there is no chat to open");
  assert.ok((await row(owner, "Question history", "Cut off").locator("p.bad").first().textContent()).length > 10, "it says why");
  assert.deepEqual(home.provider.requests.filter((text) => text !== "Hello").sort(), ["What is on today? <b>", "[cut] Tell me"]);

  const [, time] = (await row(owner, "Question history", "Morning news").textContent()).match(/For (.*?[AP]M)/);
  assert.ok((await row(owner, "Scheduled questions", "Morning news").textContent()).includes(`Once, ${time}`), "the same time in both lists: " + time);
  assert.ok(!(await row(owner, "Scheduled questions", "Every morning").textContent()).includes("haven’t approved"));
  const daily = row(owner, "Scheduled questions", "Every morning");
  assert.match(await daily.textContent(), /Every day at .*Next: .*Family Large · Stand-in/);
  assert.match(await row(owner, "Scheduled questions", "Bins").textContent(), /Every 2 weeks on Monday, Thursday at 7:30.*Next: /);
  assert.match(await row(owner, "Scheduled questions", "Rent").textContent(), /Every month on day 31 or the last day at .*Next: /);
  await daily.locator("summary").press("Enter");
  await daily.getByText("Good morning").waitFor();
  await owner.button("Stop", daily).press("Enter");
  await owner.button("Start again", daily).waitFor();
  assert.equal(await page.evaluate(() => document.activeElement.textContent), "Start again");
  await owner.button("Start again", daily).press("Enter");
  await owner.button("Stop", daily).waitFor();
  await owner.goTo("Providers and models");
  await page.getByRole("checkbox", { name: /^Family Large/ }).uncheck();
  await eventually("the model is off", async () => (await owner.api("GET", "/tasks")).body.tasks.find(({ name }) => name === "Every morning").standing === "off");
  await owner.goTo("Digests");
  await daily.getByText("Its model is turned off, so the next run won’t be sent.").waitFor();

  // Found on a phone, and by keyboard. The answer is an ordinary chat.
  await page.setViewportSize({ width: 320, height: 640 });
  const wide = await page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; });
  assert.equal(wide, 0, "it fits a small phone");
  await section(owner, "Question history").scrollIntoViewIfNeeded();
  await owner.picture("tasks-phone");
  await page.getByRole("button", { name: /^Open the chat of Morning news/ }).press("Enter");
  await page.getByRole("heading", { level: 1, name: "What is on today? <b>" }).waitFor();
  await owner.text("Hello from the stand-in.").waitFor();

  // Nobody else sees any of it, also not on the same browser.
  await kim.goTo("Digests");
  await kim.text("No question has run yet.").waitFor();
  assert.equal(await kim.page.getByText(/Morning news|Picnic|Cut off|Every morning|Bins|Rent/).count(), 0);
  await owner.button(/^Menu/).click();
  await owner.button("Sign out Sam").click();
  await owner.signInPage.waitFor();
  assert.equal(await page.getByText(/Morning news|Picnic|What is on today/).count(), 0);
}, { tasks: true });

workflow("A home that can't ask by itself shows nothing about scheduled questions", async (home) => {
  const owner = await home.furnish();
  await owner.goTo("Digests");
  await owner.page.getByRole("heading", { name: "New digest" }).waitFor();
  assert.equal(await owner.page.getByText(/question/i).count(), 0);
});

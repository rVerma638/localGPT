const { assert, eventually, workflow } = require("./helper");

/// What the page asks by itself every ten seconds, and when someone comes back to its window.
const look = (person) => person.page.evaluate(() => { dispatchEvent(new Event("focus")); });
const where = (person) => person.page.locator("#where");
const projects = async (person) => (await person.api("GET", "/projects")).body;
const section = (person, name) => person.page.locator("section", { has: person.page.getByRole("heading", { name, exact: true }) });
const member = (person, name) => section(person, "People").getByRole("listitem").filter({ hasText: name });
const title = (person, name) => person.page.getByRole("main").getByRole("heading", { name, exact: true, level: 1 });
/// Everything this page shows or keeps, except the notice that comes and goes.
const everything = (person) => person.page.evaluate(() => [document.title, document.querySelector("#app").innerText, ...[...document.querySelectorAll("textarea, input, option, [title], [aria-label]")]
  .flatMap((node) => [node.value, node.title, node.getAttribute("aria-label"), node.placeholder, node.textContent]), ...Object.entries(sessionStorage).flat()].join("\n"));

async function create(person, name) {
  await person.goTo("Projects");
  await person.page.getByLabel("Project name").fill(name);
  await person.page.getByLabel("Project name").press("Enter");
  await title(person, name).waitFor();
  return (await projects(person)).find((project) => project.name === name).id;
}

/// Goes to a project with the menu's own list, by keyboard.
async function go(person, name) {
  // It appears once the page has heard of the project.
  await where(person).locator("button", { hasText: name }).waitFor({ state: "attached" });
  await where(person).locator("summary").press("Enter");
  await person.button(name, where(person)).press("Enter");
  await person.text(name === "No project" ? "Project: none" : "Project: " + name).waitFor();
  await person.newChatPage.waitFor();
}

async function add(person, name) {
  await section(person, "People").getByLabel("Name of someone in this home").fill(name);
  await person.button("Add to project").click();
  await member(person, name).waitFor();
}

const open = async (person, name) => { await go(person, name); await person.button("Files, people and settings").click(); await title(person, name).waitFor(); };

workflow("A project has its own chats, files and search, and a reload comes back to it", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await owner.ask("Hello there");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.equal(await where(owner).isVisible(), false, "without a project there is nothing to choose");

  const id = await create(owner, "Garden");
  await eventually("the keyboard starts at the top", () => page.evaluate(() => document.activeElement.tagName === "H1"));
  assert.equal(await page.title(), "Files, people and settings · localGPT Home", "a project's name stays out of the browser's history");
  await page.getByLabel("Choose files").setInputFiles({ name: "Heron.txt", mimeType: "text/plain", buffer: Buffer.from("The heron comes at dawn.") });
  await owner.button("Heron.txt").waitFor();
  await page.getByLabel("Instructions for this project").fill("Answer like a gardener.");
  await owner.button("Save settings").press("Enter");
  await eventually("the instructions are saved", async () => (await projects(owner))[0].settings.instructions === "Answer like a gardener.");
  await owner.button("New chat in this project").click();
  await owner.text("In the project Garden").waitFor();
  assert.equal(await owner.button("Try the offline demo").count(), 0, "a demo chat is in no project");

  // Its files are offered here, and stay out of the person's own page and of other chats.
  await owner.button("Ask files").click();
  const heron = page.getByRole("checkbox", { name: /^Heron\.txt.* · Garden$/ });
  await heron.check();
  await owner.send("When does the heron come?");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.equal((await owner.savedChat()).chat.project, id);
  await page.locator("header").getByText("Garden · Family Large · Stand-in").waitFor();
  assert.deepEqual(await owner.chatList.getByRole("button").allTextContents(), ["When does the heron come?"]);
  await owner.goTo("Files and facts");
  assert.equal(await owner.text("Heron.txt").count(), 0);

  // Search stays in the project, and says so.
  const search = page.getByRole("searchbox", { name: "Search chats in Garden" });
  await search.fill("hello there");
  await owner.text("No chats in Garden have these words.").waitFor();
  await search.fill("heron");
  await owner.text("1 chat in Garden").waitFor();
  await search.fill("");

  // Outside, the list has only other chats. Search finds all of them and names the project.
  await go(owner, "No project");
  assert.deepEqual(await owner.chatList.getByRole("button").allTextContents(), ["Hello there"]);
  await owner.button("Ask files").click();
  await page.getByText("No files or facts yet.").waitFor();
  await page.getByRole("searchbox", { name: "Search chats", exact: true }).fill("heron");
  const found = page.locator(".found").getByRole("button");
  await eventually("the chat is found", async () => await found.count() === 1);
  assert.match(await found.textContent(), /Garden · /);
  await found.press("Enter");
  await owner.text("Project: Garden").waitFor();
  await title(owner, "When does the heron come?").waitFor();
  assert.equal(await found.count(), 1, "the results stay while one is open");
  await page.getByRole("searchbox").fill("");

  // A reload comes back to the chat and its project, or to a new chat there with its own unsent text.
  await owner.reload();
  await title(owner, "When does the heron come?").waitFor();
  await owner.text("Project: Garden").waitFor();
  await owner.button("New chat").click();
  await owner.newChatPage.waitFor();
  await owner.message.fill("For the garden");
  await go(owner, "No project");
  assert.equal(await owner.message.inputValue(), "");
  await owner.message.fill("For nobody else");
  await go(owner, "Garden");
  await owner.reload();
  await owner.text("In the project Garden").waitFor();
  assert.equal(await owner.message.inputValue(), "For the garden");
  await go(owner, "No project");
  assert.equal(await owner.message.inputValue(), "For nobody else");

  // A small phone.
  await page.setViewportSize({ width: 320, height: 640 });
  await owner.button(/^Menu/).click();
  await where(owner).locator("summary").click();
  await owner.button("Garden", where(owner)).click();
  await owner.text("In the project Garden").waitFor();
  assert.equal(await page.locator("nav").isVisible(), false, "the menu closes");
  await owner.button(/^Menu/).click();
  await owner.button("Files, people and settings").click();
  await title(owner, "Garden").waitFor();
  assert.equal(await page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits");
  assert.equal(home.provider.requests.length, 2, "nothing else was sent");
});

workflow("Someone taken out of a project loses everything of it at once", async (home) => {
  const sam = await home.furnish();
  const id = await create(sam, "Garden");
  const kim = await home.member(sam);
  await open(sam, "Garden");
  await add(sam, "Kim");
  await look(kim);
  await open(kim, "Garden");
  await kim.page.getByLabel("Name", { exact: true }).fill("Gate");
  await kim.page.getByLabel("Fact", { exact: true }).fill("The gate code is 2468.");
  await kim.button("Save fact").click();
  await kim.button("Gate").waitFor();
  await kim.button("New chat in this project").click();
  await kim.send("Which lock is on the gate?");
  await kim.text("Hello from the stand-in.").waitFor();
  await kim.message.fill("My secret plan");
  await kim.button("New chat").click();
  await kim.newChatPage.waitFor();
  await kim.message.fill("Another secret");
  await kim.openChat("Which lock is on the gate?");
  // Opening it moves the keyboard, also away from the search field.
  await title(kim, "Which lock is on the gate?").waitFor();
  await kim.page.getByRole("searchbox").fill("gate");
  await kim.text("1 chat in Garden").waitFor();
  const kimID = (await projects(sam))[0].members.find((each) => each.name === "Kim").id;

  const clear = async (what) => {
    await kim.text("Garden is no longer available to you.").waitFor();
    await kim.newChatPage.waitFor();
    await eventually("nothing of the project is left: " + what, async () => !/garden|gate|2468|secret/i.test(await everything(kim)));
    assert.equal(await where(kim).isVisible(), false);
    assert.equal(await kim.button("Files, people and settings").isVisible(), false);
  };
  await sam.pressTwice("Remove", "Remove Kim?", member(sam, "Kim"));
  await member(sam, "Kim").waitFor({ state: "detached" });
  await look(kim);
  await clear("chat, search and unsent text");
  await kim.reload();
  await kim.newChatPage.waitFor();
  assert.ok(!/garden|gate|secret/i.test(await everything(kim)), "also after a reload");
  assert.equal((await kim.api("GET", "/files?project=" + id)).status, 404);

  // Let in again, the chat is back and the unsent text isn't. This time a file is open.
  await add(sam, "Kim");
  await look(kim);
  await go(kim, "Garden");
  assert.equal(await kim.message.inputValue(), "");
  await kim.openChat("Which lock is on the gate?");
  await title(kim, "Which lock is on the gate?").waitFor();
  assert.equal(await kim.message.inputValue(), "");
  await kim.button("Files, people and settings").click();
  await kim.button("Gate").click();
  await kim.text("The gate code is 2468.").waitFor();
  assert.equal((await sam.api("DELETE", `/projects/${id}/members/${kimID}`)).status, 200);
  await look(kim);
  await clear("an open file");
  assert.equal(await kim.page.locator("dialog").count(), 0);

  // In the middle of a reply, the page doesn't wait to look.
  await look(sam);
  await member(sam, "Kim").waitFor({ state: "detached" });
  await add(sam, "Kim");
  await look(kim);
  await go(kim, "Garden");
  await kim.send("[hold] Who has the gate key?");
  await kim.text("The first part").waitFor();
  assert.equal((await sam.api("DELETE", `/projects/${id}/members/${kimID}`)).status, 200);
  await clear("a reply");
  assert.equal(await kim.page.getByText("The first part").count(), 0);

  // A question about something that is gone by then is refused, and clears the page too.
  await look(sam);
  await member(sam, "Kim").waitFor({ state: "detached" });
  await add(sam, "Kim");
  await look(kim);
  await go(kim, "Garden");
  const asked = home.provider.requests.length;
  assert.equal((await sam.api("DELETE", `/projects/${id}/members/${kimID}`)).status, 200);
  await kim.message.fill("Is the gate shut?");
  await kim.message.press("Enter");
  await clear("a question that was refused");
  assert.equal(home.provider.requests.length, asked, "it never reached the provider");

  // The list of projects forgets a name too, even with the keyboard on it.
  await look(sam);
  await member(sam, "Kim").waitFor({ state: "detached" });
  await add(sam, "Kim");
  await look(kim);
  await kim.goTo("Projects");
  const link = kim.page.getByRole("main").getByRole("button", { name: "Garden", exact: true });
  await link.focus();
  assert.equal((await sam.api("DELETE", `/projects/${id}/members/${kimID}`)).status, 200);
  await look(kim);
  await kim.text("You aren’t in a project yet.").waitFor();
  assert.equal(await kim.page.evaluate(() => document.activeElement.tagName), "H1", "the keyboard goes to the top");
  assert.ok(!/garden|gate/i.test(await everything(kim)));
});

workflow("Managers choose people, a model and the end of a project", async (home) => {
  const sam = await home.furnish();
  await sam.goTo("Providers and models");
  await sam.page.getByRole("checkbox", { name: /family[- ]small/i }).check();
  await eventually("both models are on", async () => (await sam.api("GET", "/models")).body.length === 2);
  const kim = await home.member(sam);
  // The page People would be drawn again under the next invitation.
  await sam.goTo("Projects");
  const robin = await home.member(sam, "Robin");
  await create(kim, "Attic");

  // Nobody else can tell that it exists, the owner included.
  await look(sam);
  await sam.goTo("Projects");
  await sam.text("You aren’t in a project yet.").waitFor();
  assert.ok(!(await everything(sam)).includes("Attic"));

  await section(kim, "People").getByLabel("Name of someone in this home").fill("Nobody");
  await kim.button("Add to project").press("Enter");
  await kim.text("Nobody in this home with that name can join a project.").waitFor();
  await add(kim, "Robin");
  await eventually("the next name can be typed", () => kim.page.evaluate(() => document.activeElement.name === "name" && document.activeElement.value === ""));
  await kim.pressTwice("Leave project", "Leave this project?", member(kim, "Kim"));
  await kim.text("Someone has to manage the project.").waitFor();

  // The suggested model comes first, and nothing takes its place when it's gone.
  await kim.page.getByLabel("Instructions for this project").fill("Be brief.");
  await kim.page.getByRole("combobox", { name: /^Suggested model/ }).selectOption({ label: "Family Small · Stand-in" });
  await kim.button("Save settings").click();
  await kim.text("Settings saved.").waitFor();
  await look(robin);
  await open(robin, "Attic");
  await robin.text("Be brief.").waitFor();
  await robin.text("Suggested model: Family Small · Stand-in").waitFor();
  for (const name of ["Add to project", "Remove", "Make manager", "Save settings", "Rename", "Delete project"]) assert.equal(await robin.button(name).count(), 0, "a member has no button " + name);
  const chosen = () => robin.page.getByLabel("Model", { exact: true }).evaluate((node) => node.selectedOptions[0]?.textContent);
  await robin.button("New chat in this project").click();
  await robin.newChatPage.waitFor();
  assert.match(await chosen(), /^Family Small/);
  const { providerID } = (await sam.api("GET", "/models")).body[0];
  assert.equal((await sam.api("PUT", `/admin/providers/${providerID}/models`, { model: "family-small", enabled: false })).status, 200);
  await robin.button("New chat").click();
  await robin.text("the model suggested for this project, is no longer available. Choose another one.").waitFor();
  assert.equal(await chosen(), "Choose a model");
  await robin.message.fill("What is in the trunk?");
  assert.equal(await robin.button("Send").isDisabled(), true);
  await robin.page.getByLabel("Model", { exact: true }).selectOption({ label: "Family Large · Stand-in (not tested)" });
  await robin.message.press("Enter");
  await robin.text("Hello from the stand-in.").waitFor();

  // What someone is typing survives a change by another manager.
  await kim.button("Make manager", member(kim, "Robin")).click();
  await member(kim, "Robin").getByText("Manager", { exact: true }).waitFor();
  await look(robin);
  await robin.button("Files, people and settings").click();
  await robin.page.getByLabel("Instructions for this project").fill("Be very brief.");
  await kim.page.getByLabel("Project name").fill("Loft");
  await kim.button("Rename").click();
  await title(kim, "Loft").waitFor();
  await look(robin);
  await title(robin, "Loft").waitFor();
  assert.equal(await robin.page.getByLabel("Instructions for this project").inputValue(), "Be very brief.");

  // Now one can leave. The other deletes the project and keeps the chat.
  await kim.pressTwice("Leave project", "Leave this project?", member(kim, "Kim"));
  await kim.text("You left the project.").waitFor();
  await kim.newChatPage.waitFor();
  await robin.openChat("What is in the trunk?");
  await title(robin, "What is in the trunk?").waitFor();
  await robin.button("Files, people and settings").click();
  await robin.pressTwice("Delete project", "Delete its files for good?");
  await robin.text("The project was deleted. Your chats from it are still here.").waitFor();
  await robin.newChatPage.waitFor();
  await robin.openChat("What is in the trunk?");
  await title(robin, "What is in the trunk?").waitFor();
  assert.ok(!/loft|attic/i.test(await everything(robin)));
  assert.deepEqual(await projects(robin), []);
});

workflow("Collections sort a project's files, and never keep or open one", async (home) => {
  const sam = await home.furnish(), { page } = sam;
  const id = await create(sam, "Garden");
  const files = section(sam, "Files and facts"), row = (person, name) => section(person, "Files and facts").locator(".files > li").filter({ has: person.page.getByRole("button", { name, exact: true }) });
  const show = (person) => person.page.getByRole("combobox", { name: /^Show/ });
  const focused = (person) => person.page.evaluate(() => document.activeElement.labels?.[0]?.firstChild.textContent ?? document.activeElement.textContent);
  const collections = async () => (await sam.api("GET", "/files?project=" + id)).body.collections;
  for (const [title, text] of [["Heron", "The heron comes at dawn."], ["Gate", "The gate code is 2468. A heron sits on it."], ["Roses", "Prune them in March."]]) {
    assert.equal((await sam.api("POST", "/facts", { title, text, project: id })).status, 200);
  }
  await look(sam);
  await row(sam, "Roses").waitFor();
  assert.equal(await show(sam).isVisible(), false, "without a collection there is nothing to choose");

  // Made with the keyboard only.
  await sam.button("New collection").press("Enter");
  await eventually("the name can be typed", async () => await focused(sam) === "Collection name");
  await page.keyboard.type("Birds");
  await page.keyboard.press("Tab");
  // The list scrolls, so some browsers stop at it first.
  if (await page.evaluate(() => document.activeElement.type !== "checkbox")) await page.keyboard.press("Tab");
  await page.getByRole("group", { name: "Files and facts in it" }).getByRole("checkbox", { name: /^Heron/ }).focus();
  await page.keyboard.press("Space");
  await sam.button("Create collection").press("Enter");
  await sam.text("Collection created.").waitFor();
  assert.equal(await show(sam).evaluate((node) => node.selectedOptions[0].textContent), "Birds (1)");
  await row(sam, "Gate").waitFor({ state: "detached" });
  await row(sam, "Heron").waitFor();
  await eventually("the keyboard goes back to where it was", async () => await focused(sam) === "New collection");

  // Search stays in it. Another choice clears the results.
  const search = files.getByRole("searchbox"), hits = files.getByRole("status").getByRole("listitem");
  assert.equal(await search.getAttribute("placeholder"), "Search in Birds");
  await search.fill("heron");
  await search.press("Enter");
  await eventually("only the file in it is found", async () => await hits.count() === 1);
  await show(sam).selectOption({ label: "All files (3)" });
  await eventually("the results are gone", async () => await hits.count() === 0);
  await row(sam, "Heron").getByText("In Birds").waitFor();
  await search.press("Enter");
  await eventually("both are found", async () => await hits.count() === 2);

  // Two people sort at once, and both changes count.
  const kim = await home.member(sam);
  await open(sam, "Garden");
  await add(sam, "Kim");
  await look(kim);
  await open(kim, "Garden");
  await show(kim).selectOption({ label: "Birds (1)" });
  await kim.button("Change collection").click();
  await kim.page.getByLabel("Collection name").fill("Pond birds");
  await kim.page.getByRole("checkbox", { name: /^Gate/ }).check();
  await show(sam).selectOption({ label: "Birds (1)" });
  await sam.button("Change collection").click();
  await page.getByRole("checkbox", { name: /^Heron/ }).uncheck();
  await page.getByRole("checkbox", { name: /^Roses/ }).check();
  await sam.button("Save collection").click();
  await sam.text("Collection saved.").waitFor();
  await look(kim);
  assert.equal(await kim.page.getByLabel("Collection name").inputValue(), "Pond birds", "looking again leaves an open form alone");
  await kim.button("Save collection").click();
  await kim.text("Collection saved.").waitFor();
  assert.deepEqual((await collections()).map((each) => [each.name, each.files.length]), [["Pond birds", 2]]);
  assert.equal(await show(kim).evaluate((node) => node.selectedOptions[0].textContent), "Pond birds (2)");
  await row(kim, "Roses").waitFor();
  await row(kim, "Gate").waitFor();
  await kim.button("New collection").click();
  await kim.page.getByLabel("Collection name").fill("pond BIRDS");
  await kim.button("Create collection").click();
  await kim.text("There is already a collection with this name.").waitFor();
  await kim.button("Cancel").click();

  // A new file is in none yet, so all are shown. A reload keeps everything.
  await kim.page.getByLabel("Name", { exact: true }).fill("Shed");
  await kim.page.getByLabel("Fact", { exact: true }).fill("The shed is blue.");
  await kim.button("Save fact").click();
  await row(kim, "Shed").waitFor();
  await row(kim, "Heron").waitFor();
  await kim.reload();
  await open(kim, "Garden");
  await show(kim).selectOption({ label: "Pond birds (2)" });
  await row(kim, "Shed").waitFor({ state: "detached" });

  // Deleting it keeps its files, and someone who was looking at it sees all of them.
  await look(sam);
  await show(sam).selectOption({ label: "Pond birds (2)" });
  await sam.pressTwice("Delete collection", "Delete it? Its files stay.");
  await sam.text("Collection deleted. Its files are still here.").waitFor();
  for (const name of ["Heron", "Gate", "Roses", "Shed"]) await row(sam, name).waitFor();
  await eventually("the keyboard stays near", async () => await focused(sam) === "New collection");
  await kim.button("Change collection").focus();
  await look(kim);
  await kim.text("This collection was deleted. All files are shown.").waitFor();
  assert.equal(await focused(kim), "New collection");
  await row(kim, "Shed").waitFor();
  assert.equal((await sam.api("GET", "/files?project=" + id)).body.files.length, 4);

  // Taken out of the project, nothing of a collection is left, also with its form open.
  assert.equal((await sam.api("POST", `/projects/${id}/collections`, { name: "Winter plans" })).status, 200);
  await look(kim);
  await show(kim).selectOption({ label: "Winter plans (0)" });
  await kim.text("Nothing is in this collection yet.").waitFor();
  await kim.button("Change collection").click();
  const kimID = (await projects(sam))[0].members.find((each) => each.name === "Kim").id;
  assert.equal((await sam.api("DELETE", `/projects/${id}/members/${kimID}`)).status, 200);
  await kim.button("Save collection").click();
  await kim.text("Garden is no longer available to you.").waitFor();
  await kim.newChatPage.waitFor();
  assert.ok(!/garden|gate|heron|winter/i.test((await everything(kim))), "nothing is left");

  // A small phone.
  await page.setViewportSize({ width: 320, height: 640 });
  await look(sam);
  await show(sam).selectOption({ label: "Winter plans (0)" });
  await sam.button("Change collection").click();
  assert.equal(await page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits");
  assert.equal(home.provider.requests.length, 0, "nothing was sent to a provider");
});

const { assert, eventually, workflow } = require("./helper");

const part = (person, name) => person.page.locator("section", { has: person.page.getByRole("heading", { name, exact: true }) });
const row = (person, where, name) => part(person, where).getByRole("listitem").filter({ hasText: name });
const focused = (page) => page.evaluate(() => document.activeElement.dataset.row ?? document.activeElement.textContent);
const goes = "What goes with your questions", would = "What would go with your questions", others = "Other facts";

const add = async (person, title, text, project) => (await person.api("POST", "/facts", { title, text, shared: false, project })).body.files.find(({ entry }) => entry.title === title).entry.id;

async function openMemory(person) {
  await person.goTo("Files and facts");
  await person.button("Choose facts that go with every question").click();
  await person.page.getByRole("heading", { level: 1, name: "Memory" }).waitFor();
}

/// Asks in a new chat and returns what the provider got.
async function sent(home, person, text, project) {
  const before = home.provider.requests.length, { body: [{ id: provider }] } = await person.api("GET", "/admin/providers");
  assert.equal((await person.api("POST", "/messages", { provider, model: "family-large", text, project })).status, 200);
  await eventually("the provider has it", () => home.provider.requests.length > before);
  return home.provider.requests.at(-1);
}

workflow("Only facts that someone read and chose go with their questions, and only while memory is on", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  const kim = await home.member(owner);
  const tea = await add(owner, "Tea", "Sam drinks green tea. <b>");
  await add(owner, "Cat", "The cat is called Bo.");
  assert.equal((await owner.api("POST", "/facts", { title: "Bins", text: "Bins go out on Monday.", shared: true })).status, 200);

  // By keyboard. Looking at a fact and leaving chooses nothing.
  await openMemory(owner);
  await owner.text("Memory is off. No fact goes along by itself.").waitFor();
  await owner.text("Facts that are shared with everyone here can’t be chosen yet.").waitFor();
  assert.equal(await page.getByText("Bins").count(), 0);
  await owner.button("Choose: Tea").press("Enter");
  await owner.text("This would go to the provider with every question you ask in a chat:").waitFor();
  await owner.text("Sam drinks green tea. <b>").waitFor();
  await page.keyboard.press("Escape");
  assert.equal(await focused(page), "Choose");
  assert.deepEqual((await owner.api("GET", "/memory")).body, { on: false, facts: [] });

  await owner.button("Choose: Tea").press("Enter");
  await owner.button("Yes, send this").press("Enter");
  await row(owner, would, "Tea").getByText("Chosen").waitFor();
  assert.equal(await focused(page), "fact-" + tea);
  assert.ok(!(await sent(home, owner, "One")).includes("tea"), "memory is still off");
  await owner.button("Turn memory on").press("Enter");
  await owner.text("Memory is on. 1 fact goes with your questions.").waitFor();
  assert.equal(await focused(page), "Turn memory off");
  await row(owner, goes, "Tea").getByText("Goes along").waitFor();
  const text = await sent(home, owner, "Two");
  assert.ok(text.includes("green tea") && !text.includes("called Bo") && !text.includes("Monday"), text);

  // Nobody else sees it, or gets it sent.
  await openMemory(kim);
  await kim.text("Memory is off.").waitFor();
  assert.equal(await kim.page.getByText(/Tea|Cat/).count(), 0);
  assert.equal((await kim.api("PUT", "/memory/facts/" + tea, { remember: true, fingerprint: "x" })).status, 404);

  // On a small phone. Taking it out counts from the next question.
  await page.setViewportSize({ width: 320, height: 640 });
  assert.equal(await page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits");
  await owner.text("A reply that already repeated a fact stays in its chat").waitFor();
  await owner.button("Don’t send: Tea").click();
  await row(owner, others, "Tea").waitFor();
  assert.equal(await focused(page), "fact-" + tea);
  assert.ok(!(await sent(home, owner, "Three")).includes("tea"));

  // A fact that was deleted elsewhere can't be chosen.
  await owner.api("DELETE", "/files/" + tea);
  await owner.button("Choose: Tea").click();
  await row(owner, others, "Tea").getByRole("alert").waitFor();
  assert.deepEqual((await owner.api("GET", "/memory")).body.facts, []);
});

workflow("A project’s facts go along only there, and new words need a new yes", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  const kim = await home.member(owner);
  const garden = (await owner.api("POST", "/projects", { name: "Garden" })).body[0].id;
  assert.equal((await owner.api("POST", `/projects/${garden}/members`, { name: "Kim" })).status, 200);
  await add(owner, "Tea", "Sam drinks green tea.");
  const beans = await add(owner, "Beans", "Beans go in the south bed.", garden);

  await openMemory(owner);
  await owner.button("Turn memory on").click();
  await owner.button("Turn memory off").waitFor();
  await owner.button("Choose: Tea").click();
  await owner.button("Yes, send this").click();
  await row(owner, goes, "Tea").waitFor();
  assert.equal(await page.getByText("Beans").count(), 0, "it isn't offered outside its project");
  await page.getByLabel("For questions you ask").selectOption("in Garden");
  await row(owner, others, "Beans").getByText("Only in Garden").waitFor();

  // Kim changes it while Sam reads. Sam's yes was for other words, so it doesn't count.
  await owner.button("Choose: Beans").click();
  await owner.text("Beans go in the south bed.").waitFor();
  assert.equal((await kim.api("PUT", "/facts/" + beans, { title: "Beans", text: "Beans go in the north bed." })).status, 200);
  await owner.button("Yes, send this").click();
  await row(owner, others, "Beans").getByText("It changed while you were reading").waitFor();
  assert.equal(await focused(page), "fact-" + beans);
  assert.ok(!(await sent(home, owner, "One", garden)).includes(" bed"));
  await owner.button("Choose: Beans").click();
  await owner.text("Beans go in the north bed.").waitFor();
  await owner.button("Yes, send this").click();
  await row(owner, goes, "Beans").waitFor();
  await owner.text("Memory is on. 2 facts go with your questions in Garden.").waitFor();
  const there = await sent(home, owner, "Two", garden), elsewhere = await sent(home, owner, "Three");
  assert.ok(there.includes("green tea") && there.includes("north bed"), there);
  assert.ok(elsewhere.includes("green tea") && !elsewhere.includes(" bed"), elsewhere);

  // Changed again after the yes. It waits for another one.
  await kim.api("PUT", "/facts/" + beans, { title: "Beans", text: "Beans go in the west bed." });
  await openMemory(owner);
  await page.getByLabel("For questions you ask").selectOption("in Garden");
  await row(owner, goes, "Beans").getByText("Someone changed it after you agreed").waitFor();
  await row(owner, goes, "Beans").getByText("Beans go in the west bed.").waitFor();
  assert.ok(!(await sent(home, owner, "Four", garden)).includes(" bed"));
  await owner.button("Send these new words: Beans").press("Enter");
  await row(owner, goes, "Beans").getByText("Goes along").waitFor();
  assert.ok((await sent(home, owner, "Five", garden)).includes("west bed"));

  // Someone who leaves the project loses its facts here too.
  await openMemory(kim);
  const { id } = (await owner.api("GET", "/projects")).body[0].members.find(({ name }) => name === "Kim");
  assert.equal((await owner.api("DELETE", `/projects/${garden}/members/${id}`)).status, 200);
  await kim.page.getByLabel("For questions you ask").selectOption("in Garden");
  await kim.alert.waitFor();
  assert.equal(await kim.page.getByLabel("For questions you ask").inputValue(), "");
  assert.equal(await kim.page.getByText("Beans").count(), 0);
});

// Parts of Home that start off, and that an admin turns on and off in the app. These homes start as the real app does.
const { assert, eventually, workflow } = require("./helper");

const row = (person, id) => person.page.locator(`[data-row="${id}"]`);
const turnOn = async (person, id, title) => {
  await person.pressTwice("Turn on", "Turn on for this home?", row(person, id));
  await person.text(`${title} are on.`).waitFor();
};

workflow("An admin turns children’s accounts and scheduled questions on and off in the app", async (home) => {
  const owner = await home.furnish(), kim = await home.member(owner);
  const features = async () => (await owner.api("GET", "/features")).body;
  assert.deepEqual(await features(), { children: false, questions: false, requests: false, devices: false });
  await owner.goTo("People");
  assert.deepEqual(await owner.page.getByLabel("Role").locator("option").allTextContents(), ["Member", "Admin"]);
  await owner.goTo("Digests");
  assert.equal(await owner.heading("Scheduled questions").count(), 0);

  // One press only asks.
  await owner.goTo("Features");
  await owner.button("Turn on", row(owner, "children")).click();
  await owner.page.keyboard.press("Escape");
  assert.equal((await features()).children, false);
  await turnOn(owner, "children", "Children’s accounts");
  await turnOn(owner, "questions", "Scheduled questions");
  assert.deepEqual(await features(), { children: true, questions: true, requests: false, devices: false });
  await owner.picture("features", { fullPage: true });
  await owner.goTo("Digests");
  await owner.heading("Scheduled questions").waitFor();
  await owner.goTo("People");
  assert.ok((await owner.page.getByLabel("Role").locator("option").allTextContents()).includes("Child"));

  // It is a setting of the home, so a restart changes nothing.
  await home.server.kill();
  await home.server.start();
  assert.deepEqual(await features(), { children: true, questions: true, requests: false, devices: false });
  const child = await home.child(owner);
  await child.ask("Hello [hold]");
  await child.text("The first part").waitFor();

  await owner.goTo("Features");
  await owner.pressTwice("Turn off", "Stop children from asking?", row(owner, "children"));
  await owner.text("Children’s accounts are off.").waitFor();
  await eventually("the child's reply stopped", async () => (await child.savedChat()).messages.at(-1).state === "stopped");
  const { chat, messages } = await child.savedChat();
  assert.ok(messages.length > 0, "the chat is kept");
  assert.equal((await child.api("POST", "/messages", { chat: chat.id, text: "And now?" })).status, 403);
  await owner.goTo("People");
  await owner.button("Rules and questions", owner.personRow("Robin")).waitFor();

  // A member has no such page and can't change it, and sees what applies.
  assert.equal(await kim.button("Features").count(), 0);
  assert.equal((await kim.api("PUT", "/admin/features", { children: true })).status, 403);
  await owner.goTo("Features");
  await owner.pressTwice("Turn off", "Send no more questions?", row(owner, "questions"));
  await owner.text("Scheduled questions are off.").waitFor();
  assert.deepEqual(await features(), { children: false, questions: false, requests: false, devices: false });
  await owner.goTo("Usage and activity");
  for (const line of ["Sam turned on children’s accounts", "Sam turned off scheduled questions"]) await owner.text(line).waitFor();
});

workflow("Features leads the owner to access from other devices", async (home) => {
  const owner = await home.furnish(), kim = await home.member(owner);
  await owner.goTo("Features");
  await owner.button("Set up access").click();
  await owner.heading("Access is off").waitFor();
  await owner.goTo("People");
  await owner.button("Make admin", owner.personRow("Kim")).click();
  await owner.button("Make member", owner.personRow("Kim")).waitFor();
  await kim.reload();
  await kim.goTo("Features");
  await kim.text("Only the owner can change this.").waitFor();
  assert.equal(await kim.button("Set up access").count(), 0);
});

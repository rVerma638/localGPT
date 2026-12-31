// Parents read a child's chats, and change nothing in them. No app offers child accounts.
const { assert, workflow } = require("./helper");

const CHATS = /\/api\/admin\/people\/[^/]+\/chats/;

async function openChats(parent) {
  await parent.goTo(/^People/).catch(() => {});
  await parent.personRow("Robin").getByRole("button", { name: "Rules and questions" }).click();
  await parent.button("Read Robin’s chats").click();
  await parent.page.getByRole("heading", { level: 1, name: "Robin’s chats" }).waitFor();
}

workflow("A parent reads a child’s chats and changes nothing", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner), { page } = owner;
  const asked = [];
  page.on("request", (request) => { if (CHATS.test(request.url())) asked.push(request.method()); });
  await openChats(owner);
  await owner.text("No chats yet.").waitFor();
  await owner.text("Robin’s own page says that parents can read them.").waitFor();

  await child.ask("Why is the sky blue?");
  await child.text("Hello from the stand-in.").waitFor();
  await child.ask("What does beer taste like? [drugs]");
  await child.text("That’s a good one to ask a parent about.").waitFor();
  // The open list follows by itself.
  await owner.lookAgain();
  await owner.button("Why is the sky blue?").click();
  await page.getByRole("heading", { level: 1, name: "Why is the sky blue?" }).waitFor();
  await owner.text("Hello from the stand-in.").waitFor();
  await owner.text("What Robin wrote is on the right.").waitFor();
  const main = page.getByRole("main");
  assert.equal(await main.getByRole("textbox").count(), 0, "a parent can’t write in it");
  assert.deepEqual(await main.getByRole("button").allInnerTexts(), ["All of Robin’s chats", "Copy reply", "Read aloud"]);
  // So does an open chat.
  await child.button("Why is the sky blue?").click();
  await child.text("Hello from the stand-in.").waitFor();
  await child.send("And at night?");
  await child.page.getByText("Hello from the stand-in.").nth(1).waitFor();
  await owner.lookAgain();
  await owner.text("And at night?").waitFor();

  await owner.button("All of Robin’s chats").click();
  await owner.button(/^What does beer taste like/).click();
  await owner.text("Home wrote this, not the AI.").waitFor();
  assert.deepEqual([...new Set(asked)], ["GET"]);
  // The parent's own chats stay apart from them.
  await owner.button("New chat").click();
  assert.equal(await page.getByRole("navigation").getByText("Why is the sky blue?").count(), 0);
}, { children: true });

workflow("A chat that can’t be read says why", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner, { deletesChats: true }), { page } = owner;
  await child.ask("A short question");
  await child.text("Hello from the stand-in.").waitFor();
  await openChats(owner);
  // The child deletes it while the list is open.
  const { body: [{ id }] } = await child.api("GET", "/chats");
  assert.equal((await child.api("DELETE", "/chats/" + id)).status, 204);
  await owner.button("A short question").click();
  await owner.alert.filter({ hasText: "This chat has been deleted." }).waitFor();
  // Someone who lost the right meanwhile gets the server's word for it.
  await page.route(CHATS, (route) => route.fulfill({ status: 403, json: { error: "Only parents can read this." } }));
  await owner.goTo(/^People/);
  await owner.personRow("Robin").getByRole("button", { name: "Rules and questions" }).click();
  await owner.button("Read Robin’s chats").click();
  await owner.alert.filter({ hasText: "Only parents can read this." }).waitFor();
}, { children: true });

workflow("A held question opens its chat, and other notes don’t", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner), { page } = owner;
  await child.ask("Why is the sky blue?");
  await child.text("Hello from the stand-in.").waitFor();
  await child.send("What does beer taste like? [drugs]");
  await child.text("That’s a good one to ask a parent about.").waitFor();
  for (const worry of ["home", "self"]) {
    await child.ask(`A made-up worry [${worry}]`);
    await child.text("Home wrote this, not the AI.").waitFor();
  }
  await owner.goTo(/^People/).catch(() => {});
  await owner.personRow("Robin").getByRole("button", { name: "Rules and questions" }).click();
  await owner.text("You may want to check in with your child.").waitFor();
  await owner.text("your child wrote about hurting themselves").waitFor();
  assert.equal(await owner.button("Read the chat").count(), 1, "only the question that is shown leads to its chat");
  await page.getByRole("listitem").filter({ hasText: "What does beer taste like?" }).getByRole("button", { name: "Read the chat" }).click();
  await page.getByRole("heading", { level: 1, name: "Robin’s chat" }).waitFor();
  // With what came before it.
  await owner.text("Why is the sky blue?").waitFor();
  await owner.text("What does beer taste like?").waitFor();
}, { children: true });

workflow("What someone wrote before the account was a child’s stays private", async (home) => {
  const owner = await home.furnish(), kim = await home.member(owner), { page } = owner;
  await kim.ask("An adult’s own question");
  await kim.text("Hello from the stand-in.").waitFor();
  const { id } = (await owner.api("GET", "/admin/people")).body.people.find(({ person }) => person.name === "Kim").person;
  // Nobody reads a member's chats, and the page doesn't offer it.
  assert.ok([400, 403, 404].includes((await owner.api("GET", `/admin/people/${id}/chats`)).status));
  await owner.goTo("People");
  assert.equal(await owner.personRow("Kim").getByRole("button", { name: "Rules and questions" }).count(), 0);
  await owner.api("PATCH", "/admin/people/" + id, { role: "child" });
  await owner.goTo("Your account");
  await owner.goTo(/^People/);
  await owner.personRow("Kim").getByRole("button", { name: "Rules and questions" }).click();
  await owner.button("Read Kim’s chats").click();
  await owner.text("No chats yet.").waitFor();
  await owner.text("1 chat from before this was a child’s account stays private.").waitFor();
  assert.equal(await page.getByText("An adult’s own question").count(), 0);
}, { children: true });

workflow("Reading a child’s chat works with the keyboard and on a small phone", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner), { page } = owner;
  await child.ask("Tell me about " + "long".repeat(40));
  await child.text("Hello from the stand-in.").waitFor();
  await page.setViewportSize({ width: 320, height: 640 });
  await openChats(owner);
  const wide = () => page.evaluate(() => document.documentElement.scrollWidth);
  assert.equal(await wide(), 320);
  await page.getByRole("main").getByRole("button", { name: /^Tell me about/ }).focus();
  await page.keyboard.press("Enter");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.equal(await wide(), 320);
  assert.equal(await page.evaluate(() => document.activeElement.tagName), "H1");
}, { children: true });

for (const [change, end, word] of [
  ["the account stops being a child’s", (owner, child) => owner.api("PATCH", "/admin/people/" + child.id, { role: "member" }), /child/i],
  ["the child deletes it", async (_, child) => child.api("DELETE", "/chats/" + (await child.savedChat()).chat.id), /deleted/],
  ["the server says no", async (owner) => { await owner.page.route(CHATS, (route) => route.fulfill({ status: 403, json: { error: "Only parents can read this." } })); return { status: 200 }; }, /Only parents/],
]) {
  workflow(`An open chat of a child goes from a parent’s screen when ${change}`, async (home) => {
    const owner = await home.furnish(), child = await home.child(owner, { deletesChats: true }), { page } = owner;
    await child.ask("Why is the sky blue?");
    await child.text("Hello from the stand-in.").waitFor();
    await openChats(owner);
    await owner.button("Why is the sky blue?").click();
    await owner.text("Hello from the stand-in.").waitFor();
    // The keyboard is in the chat.
    await owner.button("Copy reply").focus();
    assert.ok([200, 204].includes((await end(owner, child)).status));
    await owner.lookAgain();
    await owner.heading("Not available any more").waitFor();
    await owner.alert.filter({ hasText: word }).waitFor();
    assert.ok(!/sky|stand-in/.test(await page.evaluate(() => document.title + document.body.innerText)), "nothing of the chat is left");
    assert.equal(await page.evaluate(() => document.activeElement.tagName), "H1");
    await owner.button("All people").click();
    await owner.personRow("Robin").waitFor();
  }, { children: true });
}

workflow("The list of chats and the kept questions go too when the account stops being a child’s", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner), { page } = owner;
  await child.ask("What does beer taste like? [drugs]");
  await child.text("That’s a good one to ask a parent about.").waitFor();
  const role = async (role) => assert.equal((await owner.api("PATCH", "/admin/people/" + child.id, { role })).status, 200);
  const gone = async () => {
    await owner.lookAgain();
    await owner.heading("Not available any more").waitFor();
    assert.equal(await page.getByText(/beer/).count(), 0);
  };
  await openChats(owner);
  await owner.button(/beer/).focus();
  await role("member");
  await gone();
  await role("child");
  await owner.button("All people").click();
  await child.ask("And wine? What does beer have to do with it? [drugs]");
  await child.text("That’s a good one to ask a parent about.").waitFor();
  await owner.personRow("Robin").getByRole("button", { name: "Rules and questions" }).click();
  await page.getByRole("main").getByText(/beer/).first().waitFor();
  await role("member");
  await gone();
}, { children: true });

workflow("An admin who stops being one keeps nothing of a child’s chat on the screen", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner), alex = await home.member(owner, "Alex");
  const { id } = (await owner.api("GET", "/admin/people")).body.people.find(({ person }) => person.name === "Alex").person;
  await owner.api("PATCH", "/admin/people/" + id, { role: "admin" });
  await child.ask("Why is the sky blue?");
  await child.text("Hello from the stand-in.").waitFor();
  await alex.reload();
  await openChats(alex);
  await alex.button("Why is the sky blue?").click();
  await alex.text("Hello from the stand-in.").waitFor();
  await owner.api("PATCH", "/admin/people/" + id, { role: "member" });
  await alex.lookAgain();
  await alex.newChatPage.waitFor();
  assert.equal(await alex.page.getByText(/sky|stand-in/).count(), 0);
}, { children: true });

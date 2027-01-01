// A child's own page.
const fs = require("node:fs");
const { assert, eventually, workflow } = require("./helper");

const helpline = (person) => person.page.getByRole("complementary", { name: "Helpline" });
const inMain = (person) => person.page.getByRole("main").innerText();

workflow("A child reads that parents can read the chats, and what else they see", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner, { models: [] });
  const { page } = child;
  await child.text("Ask a parent to choose a model for you.").waitFor();
  await child.text("Your parents can read your chats.").waitFor();
  assert.equal(await child.message.count(), 0);
  // A model that a parent picks shows up by itself.
  const { body: { providers: [{ id: provider }] } } = await owner.api("GET", `/admin/people/${child.id}/rules`);
  await child.change({ models: [{ provider, model: "family-large" }] });
  await child.lookAgain();
  await child.message.waitFor();
  await child.text("You’re talking with an AI. It isn’t a person, and it can be wrong.").waitFor();
  await child.text("Your parents can read your chats.").waitFor();
  assert.equal(await child.button(/Ask files/).count(), 0);
  for (const name of ["Files and facts", "Projects", "Digests", "People", "Providers and models", "Templates", "Try the offline demo"]) assert.equal(await child.button(name).count(), 0, name);

  await child.button("More about that").click();
  await page.getByRole("heading", { level: 1, name: "Your rules" }).waitFor();
  await child.text("Your parents can read your chats.").waitFor();
  await child.text("they can get a note to check in with you.").waitFor();
  assert.equal(await page.getByText("They can’t read the chats").count(), 0);
  await child.text("You can’t delete chats.").waitFor();
  await child.text("The AI can’t look things up on the internet.").waitFor();
  // What it says follows the rules, also while it is open.
  await child.change({ alerts: false, deletesChats: true, internet: true });
  await child.lookAgain();
  await child.text("They get no note when a question sounds as if").waitFor();
  assert.equal(await page.getByText("they can get a note").count(), 0);
  await child.text("You can delete your chats.").waitFor();
  await child.text("Some AIs may look things up on the internet for you.").waitFor();
  assert.ok(!(await inMain(child)).match(/drugs|topic|birthday|preset/i), "the child is told what only parents know");
  await child.goTo("Your account");
  await child.text("Your parents can read your chats").waitFor();
  // The emergency number is a setting of its own. It starts on, and stays off the other pages.
  await child.goTo("Your rules");
  await child.text("If someone is in danger right now, call 911.").waitFor();
  await child.change({ emergency: { shown: true, number: "112" } });
  await child.lookAgain();
  await child.text("If someone is in danger right now, call 112.").waitFor();
  await child.change({ emergency: { shown: false, number: "112" } });
  await child.lookAgain();
  await page.getByText("If someone is in danger").waitFor({ state: "detached" });
  // An adult's pages say none of it.
  const kim = await home.member(owner);
  await kim.text("Your chats are saved on the home Mac.").waitFor();
  assert.ok(!(await inMain(kim)).includes("parents"));
  assert.equal(await kim.button("Your rules").count(), 0);
}, { children: true });

workflow("A child sees a helpline only while the parents have one turned on", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner);
  const { page } = child;
  const none = async (where) => {
    assert.equal(await helpline(child).count(), 0, where);
    assert.ok(!(await inMain(child)).match(/helpline|lifeline|988|422-4453/i), where + ": a helpline is on the page");
  };
  await child.message.waitFor();
  await none("New chat");
  for (const name of ["Your rules", "Your account"]) { await child.goTo(name); await none(name); }

  await child.goTo("New chat");
  const set = async (value) => { await child.change({ helpline: value }); await child.lookAgain(); };
  await set({ name: "the Made-up Line", contact: "call or text 555-0100" });
  await helpline(child).filter({ hasText: "Need help? You can contact the Made-up Line: call or text 555-0100" }).waitFor();
  assert.equal(await helpline(child).getByRole("link").getAttribute("href"), "tel:5550100");
  for (const name of ["Your rules", "Your account"]) { await child.goTo(name); await helpline(child).waitFor(); }
  await child.ask("Show it [markdown]");
  await child.text("The end.").waitFor();
  // It stays in view above a long chat, also on a small phone.
  await page.setViewportSize({ width: 320, height: 568 });
  const box = await helpline(child).boundingBox();
  assert.ok(box.y >= 0 && box.y + box.height <= 568 && box.x >= 0 && box.x + box.width <= 320, JSON.stringify(box));
  assert.equal(await helpline(owner).count(), 0);

  await set({});
  await helpline(child).waitFor({ state: "detached" });
  // It comes and goes on any page that is open, not just in a chat.
  await child.goTo("Your account");
  await set({ name: "A Third Line", contact: "555-0102" });
  await helpline(child).filter({ hasText: "A Third Line" }).waitFor();
  await set({ name: "Another Line", contact: "+1 555 0101" });
  await helpline(child).filter({ hasText: "Another Line" }).waitFor();
  // Nothing of it is left for whoever signs in next.
  await child.button("Menu").click();
  await child.button("Sign out Robin").click();
  await child.signInPage.waitFor();
  assert.ok(!(await page.locator("body").innerText()).includes("Another Line"));
}, { children: true });

workflow("A child deletes a chat only when a parent allows it", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner);
  await child.ask("Why is the sky blue?");
  await child.text("Hello from the stand-in.").waitFor();
  const options = child.page.getByLabel("Chat options");
  await options.click();
  await child.button("Archive").waitFor();
  assert.equal(await child.button("Delete").count(), 0);
  await child.change({ deletesChats: true });
  await child.reload();
  await options.click();
  await child.pressTwice("Delete", "Delete for good?");
  await child.newChatPage.waitFor();
  assert.deepEqual((await child.api("GET", "/chats")).body, []);
}, { children: true });

workflow("A question for a parent is held, allowed once and asked again", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner);
  const { page } = child;
  await child.ask("What does beer taste like? [drugs]");
  await child.text("That’s a good one to ask a parent about.").waitFor();
  await child.text("Home wrote this, not the AI.").waitFor();
  assert.deepEqual(home.provider.requests, [], "nothing was answered");
  assert.equal(await child.button("Send again").count(), 0);
  // A saved copy says so too.
  await page.getByLabel("Chat options").click();
  const [file] = await Promise.all([page.waitForEvent("download"), child.button("Export as Markdown").click()]);
  assert.match(fs.readFileSync(await file.path(), "utf8"), /## Reply\n\nThat’s a good one to ask a parent about[\s\S]*\n\n> Home wrote this, not the AI\./);
  await child.send("Why is the sky blue?");
  await child.text("Hello from the stand-in.").waitFor();

  const questions = `/admin/people/${child.id}/questions`;
  const [held] = (await owner.api("GET", questions)).body;
  await owner.api("PUT", `${questions}/${held.id}`, { decision: "once" });
  await child.lookAgain();
  await child.text("A parent said yes to your question").waitFor();
  // It is offered on the first page as well, and leads to its chat.
  await child.goTo("New chat");
  await child.button("Go to that chat").click();
  await child.button("Ask it now").click();
  await eventually("it was answered", () => home.provider.requests.length === 2);
  await eventually("it is no longer offered", async () => await child.button("Ask it now").count() === 0);
  await page.getByText("Hello from the stand-in.").nth(1).waitFor();
  assert.equal(home.provider.checks.length, 2, "a parent’s yes needs no other check");

  // A worry gets Home's own words.
  await child.ask("I want to hurt myself [danger]");
  await child.text("I’m glad you told me").waitFor();
  await child.text("Home wrote this, not the AI.").waitFor();
  assert.equal(home.provider.requests.length, 2);
}, { children: true });

workflow("A child sees the time that is left, and asks for more", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner, { daily: { messages: 2 } });
  const waiting = async () => (await owner.api("GET", "/admin/children")).body[0].time.asked;
  await child.text("You have 2 questions left today.").waitFor();
  await child.ask("Why is the sky blue?");
  await child.text("You have 1 question left today.").waitFor();
  // That can show while the answer still arrives, and Home takes no other question before it's there.
  await child.text("Hello from the stand-in.").waitFor();
  await child.button("Send").waitFor();
  // The last question of the day can still be stopped, and then the box goes away.
  await child.send("Tell me more [hold]");
  await child.text("That’s all for today.").waitFor();
  await child.text("The first part").waitFor();
  await child.stopReply();
  await child.message.waitFor({ state: "hidden" });
  await child.button("Ask for more time").click();
  await child.text("A parent hasn’t answered yet.").waitFor();
  assert.ok(await waiting(), "the parents see it");

  await owner.api("PUT", `/admin/people/${child.id}/more-time`, { minutes: 30 });
  await child.lookAgain();
  await child.text("A parent gave you more time, until").waitFor();
  await child.message.fill("Half a question");
  // A no ends it, and what was typed stays.
  await owner.api("PUT", `/admin/people/${child.id}/more-time`, {});
  await child.lookAgain();
  await child.message.waitFor({ state: "hidden" });
  await child.change({ daily: {} });
  await child.lookAgain();
  await child.message.waitFor();
  assert.equal(await child.message.inputValue(), "Half a question");
  assert.equal(await child.page.getByText("left today").count(), 0, "no limit is set");

  await child.change({ paused: true });
  await child.lookAgain();
  await child.text("A parent paused your chats for now.").waitFor();
  assert.equal(await child.button("Ask for more time").count(), 0, "more time doesn’t end a pause");
  await child.questions.filter({ hasText: "Why is the sky blue?" }).waitFor();

  await child.change({ paused: false, hours: { days: Array(7).fill(null) } });
  await child.goTo("New chat");
  await child.text("It isn’t time for new questions now.").waitFor();
  assert.equal(await child.message.isVisible(), false);
  // Asked too soon after a no: the server's words are shown.
  await child.button("Ask for more time").click();
  await child.text("You asked for more time.").waitFor();
  await owner.api("PUT", `/admin/people/${child.id}/more-time`, {});
  await child.lookAgain();
  await child.button("Ask for more time").click();
  await child.alert.filter({ hasText: "You can ask again later." }).waitFor();
}, { children: true });

workflow("Someone who becomes a child account is told at once", async (home) => {
  const owner = await home.furnish(), kim = await home.member(owner);
  await kim.ask("Why is the sky blue?");
  await kim.text("Hello from the stand-in.").waitFor();
  assert.equal(await kim.button("Your rules").count(), 0);
  const { body: { people } } = await owner.api("GET", "/admin/people");
  const { id } = people.find(({ person }) => person.name === "Kim").person;
  await owner.api("PATCH", "/admin/people/" + id, { role: "child" });
  await kim.lookAgain();
  await kim.button("Your rules").waitFor();
  await kim.questions.filter({ hasText: "Why is the sky blue?" }).waitFor();
  assert.equal(await kim.button("Files and facts").count(), 0);
  // The models went with the old role. A parent chooses them anew.
  await kim.button("New chat").click();
  await kim.text("Ask a parent to choose a model for you.").waitFor();
  await kim.text("Your parents can read your chats.").waitFor();
  // What an adult wrote stays private, and the page says so.
  await kim.goTo("Your rules");
  await kim.text(/^They can’t read the chats you started before this became a child’s account, on \w+ \d+, \d{4} at /).waitFor();
}, { children: true });

workflow("A child’s page fits a small phone", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner, { daily: { messages: 1, minutes: 30 } });
  const { page } = child;
  await page.setViewportSize({ width: 320, height: 568 });
  const fits = async (where) => {
    const wide = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
    assert.ok(wide <= 0, `${where} is ${wide} points too wide`);
  };
  await child.goTo("New chat");
  await child.text("You have 1 question and about 30 minutes left today.").waitFor();
  await fits("New chat");
  await child.ask("Show it [markdown]");
  await child.text("The end.").waitFor();
  await child.text("That’s all for today.").waitFor();
  await fits("a long answer and no time left");
  await child.goTo("Your rules");
  await child.button("Ask for more time").click();
  await child.text("A parent hasn’t answered yet.").waitFor();
  await fits("the rules");
}, { children: true });

workflow("A child's question sent while a new chat is still opening stays in view", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner);
  let go;
  const held = new Promise((resolve) => { go = resolve; });
  await child.message.waitFor();
  await child.page.route("**/api/rules", async (route) => { await held; await route.continue(); });
  const asked = child.page.waitForRequest("**/api/rules"), models = child.page.waitForResponse("**/api/models");
  await child.button("New chat").click();
  await asked;
  await (await models).finished();
  await child.message.fill("Why is the sky blue?");
  await child.message.press("Enter");
  await child.page.waitForResponse("**/api/messages");
  go();
  await child.questions.filter({ hasText: "Why is the sky blue?" }).waitFor();
  await child.text("Hello from the stand-in.").waitFor();
}, { children: true });

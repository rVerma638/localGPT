// A child's rules and questions, as parents see them. No app offers child accounts.
const { assert, eventually, workflow } = require("./helper");

const group = (parent, title) => parent.page.locator("details", { has: parent.page.locator("summary", { hasText: title }) }).last();
async function open(parent, title) {
  const part = group(parent, title);
  if (!await part.evaluate((node) => node.open)) await part.locator("summary").first().click();
  return part;
}

async function openRules(parent, name = "Robin") {
  await parent.goTo(/^People/).catch(() => {});
  await parent.personRow(name).getByRole("button", { name: "Rules and questions" }).click();
  await parent.page.getByRole("heading", { level: 1, name }).waitFor();
}

const inMain = (person) => person.page.getByRole("main").innerText();
/// The server's words about what the parents aren't told.
const ALERT_NOTE = "Home may suggest checking in with your child, and it doesn’t say why.";

workflow("A parent invites a child and decides about a helpline, which starts off", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  const help = async (name) => {
    const { id } = (await owner.api("GET", "/admin/children")).body.find((child) => child.name === name);
    return (await owner.api("GET", `/admin/people/${id}/rules`)).body.rules.help;
  };
  const invite = async (name, role) => {
    await page.getByLabel("Role").selectOption(role);
    await page.getByLabel("Name they’ll sign in with").fill(name);
    await owner.button("Create invitation").click();
    return page.getByLabel("Invitation for " + name).inputValue();
  };
  await owner.goTo("People");
  const choice = page.getByRole("combobox", { name: /^Helpline/ });
  const link = await invite("Robin", "Child");
  // The questions come beside the link, and saving nothing leaves the helpline off.
  await owner.text("Should Robin’s page show a helpline?").waitFor();
  await owner.text(ALERT_NOTE).waitFor();
  assert.equal((await help("Robin")).decided, false);
  assert.equal((await help("Robin")).line, undefined);
  await owner.button("Save", page.getByRole("form", { name: "Set up Robin’s account" })).click();
  assert.equal((await help("Robin")).decided, false, "a parent has to choose, also for none");
  await choice.selectOption("None");
  await page.getByLabel(/^Year of birth/).fill(String(new Date().getFullYear() - 11));
  await owner.button("Save").click();
  await choice.waitFor({ state: "detached" });
  assert.equal((await help("Robin")).decided, true);
  assert.equal((await help("Robin")).line, undefined);
  assert.equal(await page.getByLabel("Invitation for Robin").inputValue(), link, "the link stays");
  const robin = await home.person("Robin");
  await robin.join(link);
  await robin.text("Your parents can read your chats.").waitFor();
  assert.equal(await robin.page.getByRole("complementary", { name: "Helpline" }).count(), 0);

  // The second child gets one, which a parent enters, and no emergency number.
  const second = await invite("Jo", "Child");
  await choice.selectOption({ label: "the 988 Suicide & Crisis Lifeline: call or text 988" });
  await owner.text("It is for the United States.").waitFor();
  await choice.selectOption("Another one");
  await page.getByLabel("Name of the helpline").fill("the Made-up Line");
  await page.getByLabel("How to reach it").fill("call 555-0100");
  await page.getByLabel("Name the emergency number").uncheck();
  assert.equal(await page.getByLabel("Emergency number", { exact: true }).isVisible(), false);
  await owner.button("Save").click();
  await choice.waitFor({ state: "detached" });
  assert.deepEqual(await help("Jo"), { decided: true, emergency: { shown: false, number: "911" }, line: { name: "the Made-up Line", contact: "call 555-0100" } });
  const jo = await home.person("Jo");
  await jo.join(second);
  await jo.text("Need help? You can contact the Made-up Line: call 555-0100").waitFor();
  // Someone who isn't a child is invited without any of it.
  await invite("Kim", "Member");
  assert.equal(await choice.count(), 0);

  await openRules(owner, "Jo");
  await owner.text(ALERT_NOTE).waitFor();
  assert.equal(await choice.inputValue(), "own");
  await choice.selectOption("None");
  await owner.button("Save help").click();
  await eventually("it is off again", async () => !(await help("Jo")).line);
  await jo.lookAgain();
  await jo.page.getByRole("complementary", { name: "Helpline" }).waitFor({ state: "detached" });
  // The year picked the rules for the age.
  await openRules(owner);
  assert.match(await group(owner, "Hours and limits").locator("summary").innerText(), /7:00 AM to 9:00 PM.*60 questions and 90 minutes a day/s);
}, { children: true });

workflow("A parent who skipped the questions is asked again", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  const { body: { linkFor: id } } = await owner.api("POST", "/admin/people", { name: "Robin", role: "child" });
  await openRules(owner);
  await owner.text("Should Robin’s page show a helpline?").waitFor();
  assert.equal(await page.getByLabel(/^Alert the parents/).count(), 0);
  await page.getByRole("combobox", { name: /^Helpline/ }).selectOption({ label: "Childhelp: call or text 1-800-422-4453" });
  await owner.button("Save", page.getByRole("form", { name: "Set up Robin’s account" })).click();
  await page.getByLabel(/^Alert the parents/).waitFor();
  assert.deepEqual((await owner.api("GET", `/admin/people/${id}/rules`)).body.rules.help.line, { name: "Childhelp", contact: "call or text 1-800-422-4453" });
  await owner.text(ALERT_NOTE).waitFor();
}, { children: true });

workflow("A parent allows a provider, picks a model and sets the rules", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  const { body: { linkFor: id } } = await owner.api("POST", "/admin/people", { name: "Robin", role: "child" });
  const saved = async () => (await owner.api("GET", `/admin/people/${id}/rules`)).body.rules;
  await owner.api("PATCH", `/admin/people/${id}/rules`, { helpline: {} });
  await openRules(owner);
  const models = await open(owner, "Models");
  await models.locator("summary", { hasText: "No question can be asked yet" }).waitFor();
  await owner.text("This model runs on this Mac, so questions stay here.").waitFor();
  assert.equal(await models.getByRole("checkbox").count(), 0, "a model comes after the yes");
  await owner.button("Allow Stand-in for children").click();
  await models.getByRole("checkbox", { name: /Family Large/ }).check();
  await models.getByRole("button", { name: "Save", exact: true }).click();
  await models.locator("summary", { hasText: "Family Large" }).waitFor();
  assert.deepEqual((await saved()).models.map(({ model }) => model), ["family-large"]);
  // The keyboard goes on from the group that was saved.
  assert.match(await page.evaluate(() => document.activeElement.textContent), /^Models/);

  const time = await open(owner, "Hours and limits");
  await time.getByLabel("Every day from").fill("08:30");
  await time.getByLabel("Every day to").fill("00:00");
  await time.getByLabel("Questions a day").fill("");
  await time.getByLabel("Minutes a day").fill("45");
  await time.getByRole("button", { name: "Save" }).click();
  await time.locator("summary", { hasText: "8:30 AM to midnight · 45 minutes a day" }).waitFor();
  let rules = await saved();
  assert.deepEqual(rules.hours.days, Array(7).fill({ from: 510, to: 1440 }));
  assert.deepEqual(rules.daily, { minutes: 45 });
  await time.getByLabel("The same hours every day").uncheck();
  await time.getByLabel("Sunday from").fill("");
  await time.getByLabel("Sunday to").fill("");
  await time.getByLabel("Monday from").fill("20:00");
  await time.getByLabel("Monday to").fill("09:00");
  await time.getByRole("button", { name: "Save" }).click();
  await owner.alert.filter({ hasText: "The end has to be after the start on Monday." }).waitFor();
  await time.getByLabel("Monday to").fill("21:00");
  await time.getByLabel("Minutes a day").fill("1441");
  await time.getByRole("button", { name: "Save" }).click();
  await owner.alert.filter({ hasText: "Minutes a day has to be a whole number from 0 to 1,440, or empty for no limit." }).waitFor();
  await time.getByLabel("Minutes a day").fill("45");
  await time.getByRole("button", { name: "Save" }).click();
  await time.locator("summary", { hasText: "different each day" }).waitFor();
  rules = await saved();
  assert.deepEqual([rules.hours.days[0], rules.hours.days[1], rules.hours.days[2]], [null, { from: 1200, to: 1260 }, { from: 510, to: 1440 }]);

  const topics = await open(owner, "Topics and words");
  await topics.getByLabel("Alcohol, drugs and gambling").selectOption("Answer with care");
  await topics.getByLabel("How the AI talks").selectOption("Plain words, for a teenager");
  await topics.getByRole("button", { name: "Save" }).click();
  await topics.locator("summary", { hasText: "5 topics for a parent first" }).waitFor();
  rules = await saved();
  assert.deepEqual([rules.topics.drugs, rules.topics.adult, rules.voice], ["careful", "parent", "teen"]);

  // A single yes or no is saved at once, and goes back when that fails.
  await owner.page.getByLabel(/^Alert the parents/).uncheck();
  await eventually("alerts are off", async () => (await saved()).alerts === false);
  const more = await open(owner, "Internet and deleting chats");
  await page.route("**/rules", (route) => route.request().method() === "PATCH" ? route.abort() : route.continue());
  // It is unchecked again by the time the click is over, so `check` would wait for good.
  await more.getByLabel("Robin can delete chats").click();
  await owner.alert.filter({ hasText: "isn’t answering" }).waitFor();
  assert.equal(await more.getByLabel("Robin can delete chats").isChecked(), false);
  await page.unroute("**/rules");
  await more.getByLabel("Robin can delete chats").click();
  await more.locator("summary", { hasText: "· can delete chats" }).waitFor();

  // A birthday that asks for other rules only suggests them.
  const age = await open(owner, "Age");
  await age.getByLabel("Year of birth").fill(String(new Date().getFullYear() - 14));
  await age.getByLabel("Month").selectOption("January");
  await age.getByLabel("Day").fill("1");
  await age.getByRole("button", { name: "Save birthday" }).click();
  await owner.text("Robin is 14 now.").waitFor();
  assert.equal((await saved()).daily.minutes, 45, "nothing changed by itself");
  await owner.button("Keep the rules as they are").click();
  await owner.text("Robin is 14 now.").waitFor({ state: "detached" });
  await age.getByLabel("Start again with the rules for an age").selectOption("13 to 15");
  await age.getByRole("button", { name: "Use these rules" }).click();
  await eventually("the rules for the age are in place", async () => (await saved()).daily.minutes === 120);
  assert.equal((await saved()).models.length, 1, "the models stay");

  // Taking the yes back closes the provider for every child.
  const provider = await open(owner, "Models");
  await owner.pressTwice("Stop it for children", "Stop it for every child?", provider);
  await provider.locator("summary", { hasText: "No question can be asked yet" }).waitFor();
}, { children: true });

workflow("Parents see what waits for them, and answer it", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner, { daily: { messages: 1 } }), kim = await home.member(owner), { page } = owner;
  await child.ask("What does beer taste like? [drugs]");
  await child.text("That’s a good one to ask a parent about.").waitFor();
  await child.ask("Someone here hurts me [home]");
  await child.text("Home wrote this, not the AI.").waitFor();
  await child.ask("I hurt myself [self]");
  await child.text("Home wrote this, not the AI.").waitFor();
  await child.ask("They all laugh at me [bullied]");
  await child.text("Hello from the stand-in.").waitFor();
  // What Home kept back isn't one of the day's questions.
  await child.text("That’s all for today.").waitFor();
  await child.button("Ask for more time").click();
  await child.text("A parent hasn’t answered yet.").waitFor();

  await owner.lookAgain();
  await owner.button(/^People 5 waiting$/).waitFor();
  assert.equal(await page.title(), "People · localGPT Home", "the number stays out of the tab");
  await owner.goTo(/^People/).catch(() => {});
  const row = owner.personRow("Robin");
  await row.getByText("Asked for more time.").waitFor();
  await row.getByText("4 questions or alerts to look at.").waitFor();
  await openRules(owner);
  await owner.text("Robin asked for more time at").waitFor();
  await owner.button("Give 30 minutes").click();
  await owner.text("Extra time until").waitFor();
  // Two of them never show what the child wrote, and one never says why.
  const listed = (text) => page.getByRole("listitem").filter({ hasText: text });
  const hint = listed("You may want to check in with your child."), harm = listed("your child wrote about hurting themselves");
  assert.match(await hint.innerText(), /^You may want to check in with your child\.\n+[^\n]*\d+:\d\d [AP]M\n+I’ve read it$/);
  assert.match(await harm.innerText(), /^Alert: It sounds as if/);
  assert.ok(!(await inMain(owner)).match(/hurts me|hurt myself|undefined/));
  assert.equal(await hint.getByRole("link").count() + await harm.getByRole("link").count(), 0);
  await hint.getByRole("button", { name: "I’ve read it" }).click();
  await harm.getByRole("button", { name: "I’ve read it" }).click();

  const alert = listed("They all laugh at me");
  await alert.getByText("Alert:").waitFor();
  await alert.getByRole("button", { name: "I’ve read it" }).click();
  const held = page.getByRole("listitem").filter({ hasText: "What does beer taste like?" });
  await held.getByText("Alcohol, drugs and gambling").first().waitFor();
  await held.getByRole("button", { name: "Allow it once" }).click();
  await owner.text("Nothing is waiting for you.").waitFor();
  await owner.button("People").waitFor();
  await child.lookAgain();
  await child.button("New chat").click();
  await child.button("Go to that chat").click();
  await child.button("Ask it now").click();
  await child.text("Hello from the stand-in.").waitFor();
  await owner.lookAgain();
  await page.getByText("Earlier (4)").click();
  await owner.text("You said yes, and it was asked again.").waitFor();

  // Always counts for the topic from then on.
  await child.ask("And what is wine? [drugs]");
  await child.text("That’s a good one to ask a parent about.").waitFor();
  await owner.lookAgain();
  await owner.button("Always allow: Alcohol, drugs and gambling").click();
  await group(owner, "Topics and words").locator("summary", { hasText: "5 topics for a parent first" }).waitFor();

  await owner.button("Pause now").click();
  await owner.text("No question is answered until you end it.").waitFor();
  await child.lookAgain();
  await child.text("A parent paused your chats for now.").waitFor();
  await owner.button("End the pause").click();
  await owner.text("Extra time until").waitFor();

  // Someone who isn't a parent has no way to any of it.
  await kim.goTo("Your account");
  assert.equal(await kim.button(/^People/).count(), 0);
  for (const where of ["/admin/children", `/admin/people/${child.id}/rules`, `/admin/people/${child.id}/questions`]) assert.equal((await kim.api("GET", where)).status, 403, where);
}, { children: true });

workflow("What a parent has typed stays while news arrives", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner), { page } = owner;
  await openRules(owner);
  const time = await open(owner, "Hours and limits");
  await time.getByLabel("Minutes a day").fill("17");
  await child.ask("What does beer taste like? [drugs]");
  await child.text("That’s a good one to ask a parent about.").waitFor();
  await owner.lookAgain();
  await owner.button("Allow it once").waitFor();
  assert.equal(await time.getByLabel("Minutes a day").inputValue(), "17");
  assert.equal(await time.evaluate((node) => node.open), true);
  assert.match(await page.evaluate(() => document.activeElement.closest("label").textContent), /Minutes a day/);
}, { children: true });

workflow("The owner makes a member a child account, and back", async (home) => {
  const owner = await home.furnish();
  await home.member(owner);
  await owner.goTo("People");
  const row = owner.personRow("Kim");
  await owner.pressTwice("Make child account", "Close files, projects and schedules?", row);
  await row.getByText("Child", { exact: true }).waitFor();
  await row.getByRole("button", { name: "Rules and questions" }).waitFor();
  await owner.pressTwice("Make member", "End all rules?", row);
  await row.getByText("Member", { exact: true }).waitFor();
  assert.equal(await row.getByRole("button", { name: "Rules and questions" }).count(), 0);
}, { children: true });

workflow("Without child accounts, nothing offers them", async (home) => {
  const owner = await home.furnish();
  await home.member(owner);
  await owner.goTo("People");
  assert.deepEqual(await owner.page.getByLabel("Role").getByRole("option").allInnerTexts(), ["Member", "Admin"]);
  assert.equal(await owner.button("Make child account").count(), 0);
  await owner.text("No page here shows another person’s chats.").waitFor();
  assert.equal(await owner.page.getByText(/helpline/i).filter({ visible: true }).count(), 0);
});

workflow("A child’s rules fit a small phone", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner), { page } = owner;
  await child.ask("What does beer taste like? [drugs]");
  await child.text("That’s a good one to ask a parent about.").waitFor();
  await page.setViewportSize({ width: 320, height: 640 });
  const fits = async (where) => {
    const wide = await page.evaluate(() => { const scroll = document.querySelector(".scroll"); return Math.max(document.documentElement.scrollWidth - innerWidth, scroll.scrollWidth - scroll.clientWidth); });
    assert.ok(wide <= 0, `${where} is ${wide} points too wide`);
  };
  await owner.button("Menu").click();
  await owner.button(/^People/).click();
  await page.getByLabel("Role").selectOption("Child");
  await fits("the invitation");
  await owner.personRow("Robin").getByRole("button", { name: "Rules and questions" }).click();
  await owner.button("Allow it once").waitFor();
  for (const title of ["Models", "Hours and limits", "Topics and words", "Age", "Internet and deleting chats"]) { await open(owner, title); await fits(title); }
  await page.getByLabel("The same hours every day").uncheck();
  await fits("hours for each day");
}, { children: true });

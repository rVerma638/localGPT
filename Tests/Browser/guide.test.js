// The words and choices for every child, as one text that parents change. No app offers child accounts.
const fs = require("node:fs"), path = require("node:path");
const { assert, eventually, workflow } = require("./helper");

const REPLY = "That’s a good one to ask a parent about. I’ve let them know you’d like to talk about it.";
const guide = async (parent) => (await parent.api("GET", "/admin/children/guide")).body;
const box = (parent) => parent.page.getByRole("textbox", { name: "Text", exact: true });
/// The part of the field that is selected, and whether it can be seen.
const selected = (field) => field.evaluate((node) => node.value.slice(node.selectionStart, node.selectionEnd));

async function openText(parent) {
  await parent.goTo(/^People/).catch(() => {});
  await parent.button("Read or change the text").click();
  await parent.page.getByRole("heading", { level: 1, name: "How Home talks with children" }).waitFor();
}

workflow("A parent changes the words for children, and the next question gets them", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner), kim = await home.member(owner), { page } = owner;
  await openText(owner);
  await owner.text("This is the text that came with the app.").waitFor();
  assert.equal(await owner.button("Use the app’s text").count(), 0);
  const { text } = await guide(owner);
  assert.equal(await box(owner).inputValue(), text);
  await box(owner).fill(text.replace(REPLY, "Let’s ask your family about that one."));
  await owner.text("You have changes that aren’t saved.").waitFor();
  await child.ask("What does beer taste like? [drugs]");
  await child.text(REPLY).waitFor();
  await owner.button("Save").click();
  await owner.text("This home has its own text.").waitFor();
  await child.ask("And what is wine? [drugs]");
  await child.text("Let’s ask your family about that one.").waitFor();

  // Back to the app's words, which also takes a save.
  await owner.pressTwice("Use the app’s text", "Replace all of it here?");
  assert.notEqual((await guide(owner)).text, text);
  await owner.button("Save").click();
  await owner.text("This is the text that came with the app.").waitFor();
  assert.equal((await guide(owner)).text, text);

  // Only parents get to it.
  assert.equal(await kim.button(/^People/).count(), 0);
  for (const person of [kim, child]) assert.equal((await person.api("GET", "/admin/children/guide")).status, 403);
  assert.equal(await page.getByRole("alert").filter({ visible: true }).count(), 0);
}, { children: true });

workflow("A mistake in the text for children is shown with its line, and nothing is lost", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  await home.child(owner);
  await openText(owner);
  const { text, file } = await guide(owner);
  await owner.text(file).waitFor();
  const wrong = text.replace("## Topics\n", "## Topix\n");
  await box(owner).fill(wrong);
  await owner.button("Save").click();
  const line = wrong.split("\n").indexOf("## Topix") + 1;
  await owner.alert.filter({ hasText: `Line ${line}:` }).waitFor();
  assert.equal(await selected(box(owner)), "## Topix");
  // The selected line is inside the visible part of the field.
  assert.ok(await box(owner).evaluate((node) => node.scrollTop > 200), "the field stayed at its top");
  assert.equal((await guide(owner)).text, text);
  // What was typed waits while another page is open.
  await owner.goTo("Your account");
  await openText(owner);
  assert.equal(await box(owner).inputValue(), wrong);
  await owner.pressTwice("Undo my changes", "Lose what you typed?");
  assert.equal(await box(owner).inputValue(), text);

  // The same mistake in the file itself.
  const onDisk = path.join(home.server.folder, "children.md");
  assert.ok(fs.existsSync(onDisk));
  fs.writeFileSync(onDisk, wrong);
  await owner.lookAgain();
  await owner.text(`The file has a mistake in line ${line}.`).waitFor();
  assert.equal(await box(owner).inputValue(), text, "the last good text stays");
  await owner.goTo(/^People/);
  await owner.personRow("Robin").getByRole("button", { name: "Rules and questions" }).click();
  await owner.text("The text for children has a mistake.").waitFor();
  await owner.button("Correct it").click();
  await owner.button("Correct the file’s text").click();
  assert.equal(await selected(box(owner)), "## Topix");
  await box(owner).fill(wrong.replace("## Topix", "## Topics"));
  await owner.button("Save").click();
  await page.getByText("The file has a mistake in line").waitFor({ state: "detached" });
  await eventually("the file is right again", async () => fs.readFileSync(onDisk, "utf8") === text);
}, { children: true });

workflow("Two parents don’t save over each other’s words for children", async (home) => {
  const owner = await home.furnish();
  await openText(owner);
  const { text, fingerprint } = await guide(owner);
  await box(owner).fill(text.replace(REPLY, "Mine."));
  const theirs = text.replace(REPLY, "Theirs.");
  assert.equal((await owner.api("PUT", "/admin/children/guide", { text: theirs, fingerprint })).status, 200);
  await owner.lookAgain();
  assert.ok((await box(owner).inputValue()).includes("Mine."), "what someone types stays");
  await owner.button("Save").click();
  await owner.button("Show the newer text").waitFor();
  assert.equal((await guide(owner)).text, theirs);
  // Also after another page.
  await owner.goTo("Your account");
  await openText(owner);
  assert.ok((await box(owner).inputValue()).includes("Mine."));
  await owner.button("Save").click();
  await owner.alert.waitFor();
  assert.equal((await guide(owner)).text, theirs);
  await owner.pressTwice("Show the newer text", "Lose what you typed?");
  await eventually("the newer text is there", async () => await box(owner).inputValue() === theirs);
  // Without changes of one's own, the page follows by itself.
  const next = await guide(owner);
  await owner.api("PUT", "/admin/children/guide", { text, fingerprint: next.fingerprint });
  await owner.lookAgain();
  await eventually("the page follows", async () => await box(owner).inputValue() === text);
}, { children: true });

workflow("The text for children fits a small phone, and is offered only with child accounts", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  await page.setViewportSize({ width: 320, height: 568 });
  await openText(owner);
  assert.equal(await page.evaluate(() => document.documentElement.scrollWidth), 320);
  await box(owner).press("End");
  await page.keyboard.type("!");
  // Tab leaves the box and writes nothing. Where it goes differs: Safari passes over buttons with plain Tab.
  const text = await box(owner).inputValue(), inBox = () => box(owner).evaluate((node) => node === document.activeElement);
  await page.keyboard.press("Tab");
  assert.equal(await inBox(), false);
  assert.equal(await box(owner).inputValue(), text);
  // Save comes right after the box, which every browser shows on the way back.
  await owner.button("Save").focus();
  await page.keyboard.press("Shift+Tab");
  assert.equal(await inBox(), true);
}, { children: true });

workflow("Without child accounts, nobody is offered the text for children", async (home) => {
  const owner = await home.furnish();
  await owner.goTo("People");
  await owner.text("Invite someone").waitFor();
  assert.equal(await owner.button("Read or change the text").count(), 0);
});

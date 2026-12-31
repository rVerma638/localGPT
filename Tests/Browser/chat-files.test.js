const { assert, eventually, workflow } = require("./helper");

const text = (name, content) => ({ name, mimeType: "text/plain", buffer: Buffer.from(content) });
const boiler = text("Boiler.txt", "The boiler code is 4417.\n"), shed = text("Shed.txt", "The heron ladder is in the shed.\n");

const going = ({ page }) => page.getByRole("list", { name: "Files for your next question" });
const names = async (person) => going(person).getByRole("listitem").getByRole("button").evaluateAll((buttons) => buttons.filter((button) => !button.ariaLabel).map((button) => button.textContent));
const adding = ({ page }) => page.getByLabel("Add files to this chat only");
const goes = async (person, ...expected) => {
  await eventually("the files are " + expected, async () => String(await names(person)) === String(expected));
  await person.button("Ask files" + (expected.length ? ` (${expected.length})` : "")).waitFor();
};
const replies = (person, number) => eventually("the reply is there", async () => {
  const { messages } = await person.savedChat();
  return messages.length === 2 * number && messages.at(-1).state === "done" && await person.button("Send").count();
});

workflow("A file is added to one chat, named before Send, and goes only with the question", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  await owner.addFile("Bins.txt", "The bins go out on Friday.");
  await owner.goTo("New chat");
  assert.equal(await going(owner).isVisible(), false);
  await owner.button("Ask files").click();
  // A file that can't be read doesn't hold up the one after it.
  await adding(owner).setInputFiles([{ name: "Lamp.png", mimeType: "image/png", buffer: Buffer.from([0x89, 0x50, 0, 0xff]) }, boiler]);
  await owner.text("Added Boiler.txt. Nothing was sent.").waitFor();
  await owner.text("Lamp.png: This file is not UTF-8 text or a PDF.").waitFor();
  await goes(owner, "Boiler.txt");
  await owner.text("Nothing is sent until you press Send.").waitFor();
  // The same file under another name is the one that is here.
  const copied = page.waitForResponse("**/api/chat-files");
  await adding(owner).setInputFiles([{ ...boiler, name: "Copy.txt" }]);
  await owner.text("Copy.txt is already here as “Boiler.txt”.").waitFor();
  const copy = (await (await copied).json()).entry.id;
  await eventually("the copy is gone", async () => (await owner.api("GET", "/files/" + copy)).status === 404);
  await page.getByRole("checkbox", { name: /Bins/ }).check();
  await goes(owner, "Boiler.txt", "Bins.txt");
  await owner.picture("chat-files-new");
  await owner.button("Boiler.txt").click();
  await page.getByRole("dialog").getByText("The boiler code is 4417.").waitFor();
  await page.keyboard.press("Escape");
  await owner.button("Ask files (2)").click();

  // It is in no list, and the choice is still there after a look around.
  await owner.goTo("Files and facts");
  await owner.fileRow("Bins.txt").waitFor();
  assert.equal(await owner.text("Boiler.txt").count(), 0);
  await owner.goTo("New chat");
  await goes(owner, "Boiler.txt", "Bins.txt");
  await owner.button("Take out Bins.txt").click();
  await goes(owner, "Boiler.txt");
  assert.equal(home.provider.requests.length, 0, "nothing was sent before Send");

  await owner.send("What is the boiler code?");
  await owner.button("S1").click();
  await page.getByRole("dialog").getByText("The boiler code is 4417.").waitFor();
  await page.keyboard.press("Escape");
  assert.equal(home.provider.requests.length, 1);
  assert.ok(home.provider.requests[0].includes("The boiler code is 4417.") && !home.provider.requests[0].includes("Friday"));
  await goes(owner, "Boiler.txt");
  await owner.text("Matching passages go along with each question.").waitFor();
  await owner.goTo("New chat");
  await goes(owner);
  assert.equal(await going(owner).isVisible(), false, "another chat starts without it");
});

workflow("A chat’s files change with its next question, and the page says what still goes along", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  await owner.addFile("Bins.txt", "The bins go out on Friday.");
  await owner.ask("Good morning");
  await replies(owner, 1);
  await goes(owner);
  await owner.button("Ask files").click();
  await adding(owner).setInputFiles([boiler]);
  await owner.text("“Boiler.txt” goes along from your next question on.").waitFor();
  assert.deepEqual((await owner.savedChat()).chat.files, [], "the chat changes only with a question");

  // Another chat has files of its own, and the choice waits here.
  await owner.goTo("New chat");
  await goes(owner);
  await owner.openChat("Good morning");
  await goes(owner, "Boiler.txt");
  await owner.send("What is the boiler code?");
  await replies(owner, 2);
  await page.getByLabel("Sources").waitFor();
  assert.ok(home.provider.requests.at(-1).includes("The boiler code is 4417."));
  await owner.text("Matching passages go along with each question.").waitFor();

  // Taking it out leaves the keyboard near, and it can be put back.
  const out = owner.button("Take out Boiler.txt");
  await out.focus();
  await page.keyboard.press("Enter");
  await owner.text("Your next question goes without “Boiler.txt”. The conversation so far still goes along, with what was said about it.").waitFor();
  assert.equal(await page.evaluate(() => document.activeElement.textContent), "Ask files");
  await page.keyboard.press("Enter");
  const box = page.getByRole("checkbox", { name: /^Boiler\.txt.*Only in this chat$/ });
  await box.check();
  await goes(owner, "Boiler.txt");
  await owner.text("Matching passages go along with each question.").waitFor();
  await box.uncheck();
  await page.getByRole("checkbox", { name: /Bins/ }).check();
  await goes(owner, "Bins.txt");
  await owner.picture("chat-files-changed");
  await owner.send("When do the bins go out?");
  await replies(owner, 3);
  assert.ok(home.provider.requests.at(-1).includes("Friday") && !home.provider.requests.at(-1).includes("The boiler code is 4417."));

  // Without any file the chat goes on as an ordinary one, and the earlier source still opens.
  await owner.button("Take out Bins.txt").click();
  await owner.send("Thank you");
  await replies(owner, 4);
  assert.equal(home.provider.requests.at(-1), "Thank you");
  assert.deepEqual((await owner.savedChat()).chat.files, []);
  assert.equal(await going(owner).isVisible(), false);
  await owner.reload();
  await owner.button("S1").click();
  await page.getByRole("dialog").getByText("The boiler code is 4417.").waitFor();
});

workflow("A question waits for a file that is being added, and one that was taken out is gone", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  await owner.ask("Good morning");
  await replies(owner, 1);
  const waiting = [];
  await page.route("**/api/chat-files", (route) => { waiting.push(route); });
  await owner.button("Ask files").click();
  await adding(owner).setInputFiles([boiler]);
  await owner.text("Adding Boiler.txt…").waitFor();
  await owner.message.fill("What is the boiler code?");
  assert.equal(await owner.button("Send").isDisabled(), true);
  await owner.message.press("Enter");
  await owner.text("A file is still being added.").waitFor();

  // It arrives in the chat it was added to, whichever is open by then.
  await owner.goTo("New chat");
  await owner.message.fill("Something else");
  assert.equal(await owner.button("Send").isDisabled(), false, "another chat doesn't wait");
  await owner.message.fill("");
  await eventually("the file is on its way", () => waiting.length === 1);
  const arrived = page.waitForResponse("**/api/chat-files");
  await waiting.pop().continue();
  const { entry } = await (await arrived).json();
  await goes(owner);
  await owner.openChat("Good morning");
  await goes(owner, "Boiler.txt");
  assert.equal(await owner.message.inputValue(), "What is the boiler code?");
  assert.equal(home.provider.requests.length, 1);

  // A file that no question went with isn't kept on the home Mac.
  assert.equal((await owner.api("GET", "/files/" + entry.id)).status, 200);
  await owner.button("Take out Boiler.txt").click();
  await goes(owner);
  assert.equal((await owner.api("GET", "/files/" + entry.id)).status, 404);
  await owner.message.press("Enter");
  await replies(owner, 2);
  assert.equal(home.provider.requests.at(-1), "What is the boiler code?");
});

workflow("A file that is no longer someone’s to use stops the question, and nothing is sent", async (home) => {
  const owner = await home.furnish(), kim = await home.member(owner);
  await owner.goTo("Files and facts");
  await owner.page.getByRole("checkbox", { name: /Share|everyone/i }).first().check();
  await owner.page.getByLabel("Choose files").setInputFiles([shed]);
  await owner.button("Shed.txt").waitFor();
  await kim.ask("Good morning");
  await replies(kim, 1);
  await kim.button("Ask files").click();
  await kim.page.getByRole("checkbox", { name: /Shed.*Shared/ }).check();
  await adding(kim).setInputFiles([boiler]);
  await goes(kim, "Shed.txt", "Boiler.txt");
  await kim.button("Ask files (2)").click();
  await owner.pressTwice("Remove", "Remove it for good?", owner.fileRow("Shed.txt"));
  await owner.fileRow("Shed.txt").waitFor({ state: "detached" });
  await kim.message.fill("Where is the heron ladder?");
  await kim.message.press("Enter");
  await kim.alert.filter({ hasText: "nothing was sent" }).waitFor();
  assert.equal(await kim.message.inputValue(), "Where is the heron ladder?");
  assert.equal(home.provider.requests.length, 1);
  // The list drops it once it is opened, and Kim's own file stays Kim's.
  await kim.button("Ask files (2)").click();
  await goes(kim, "Boiler.txt");
  await kim.send("What is the boiler code?");
  await replies(kim, 2);
  assert.ok(home.provider.requests.at(-1).includes("The boiler code is 4417."));
  await owner.goTo("New chat");
  await owner.button("Ask files").click();
  await owner.text("No files or facts yet.").waitFor();
  const { chat: { files: [id] } } = await kim.savedChat();
  assert.equal((await owner.api("GET", "/files/" + id)).status, 404);
});

workflow("The same file in two tabs is two files, so taking one out leaves the other", async (home) => {
  const owner = await home.furnish(), other = await home.person("Sam");
  await other.signIn();
  await other.newChatPage.waitFor();
  await owner.goTo("New chat");
  for (const tab of [owner, other]) {
    await tab.button("Ask files").click();
    await adding(tab).setInputFiles([boiler]);
    await goes(tab, "Boiler.txt");
  }
  await owner.button("Take out Boiler.txt").click();
  await goes(owner);
  await other.send("What is the boiler code?");
  await other.page.getByLabel("Sources").waitFor();
  assert.ok(home.provider.requests.at(-1).includes("The boiler code is 4417."));

  // Deleting that chat leaves a file that was added again since.
  await owner.button("Ask files").click();
  await adding(owner).setInputFiles([boiler]);
  await goes(owner, "Boiler.txt");
  await other.page.getByLabel("Chat options").click();
  await other.pressTwice("Delete", "Delete for good?");
  await other.newChatPage.waitFor();
  await owner.send("Which boiler code is it?");
  await owner.page.getByLabel("Sources").waitFor();
  assert.ok(home.provider.requests.at(-1).includes("The boiler code is 4417."));
});

workflow("Files above Send fit a small phone, in light and dark", async (home) => {
  const owner = await home.furnish();
  const phone = await home.person("Sam", { viewport: { width: 320, height: 640 }, hasTouch: true, colorScheme: "dark" }), { page } = phone;
  await phone.signIn();
  await phone.newChatPage.waitFor();
  await phone.button("Ask files").click();
  await adding(phone).setInputFiles([text("A file with quite a long name that has to wrap somewhere.txt", "One line.\n"), text("Averylongnamewithoutanyspaceinitthatcannotwrapbyitself.txt", "Another line.\n"), boiler, shed]);
  await phone.button("Ask files (4)").waitFor();
  await phone.text("Added 4 files. Nothing was sent.").waitFor();
  await phone.picture("chat-files-phone-open");
  await phone.message.fill("What is the boiler code?");
  const check = async (height) => {
    const wide = await page.evaluate(() => [document.documentElement, ...document.querySelectorAll(".compose, .going, .going *, .picker, .picker *")]
      .filter((node) => node.scrollWidth > node.clientWidth + 1 && getComputedStyle(node).display !== "inline" && node.localName !== "input").map((node) => node.className || node.localName));
    assert.deepEqual(wide, [], "it fits");
    // The message box takes its new height just after the screen has turned.
    await eventually("Send and the message stay in view", async () => {
      const box = await page.locator(".compose .box").boundingBox();
      const places = await Promise.all([phone.button("Send"), phone.message].map((button) => button.boundingBox()));
      return places.every((place) => place.y >= 0 && place.y + place.height <= height && place.x + place.width <= box.x + box.width);
    }, 2000);
    for (const button of await going(phone).getByRole("button", { name: /^Take out/ }).all()) {
      const { width, height } = await button.boundingBox();
      assert.ok(width >= 44 && height >= 44, `a button is ${width} × ${height}`);
    }
  };
  // With the choice open too, on a phone of an ordinary size.
  await page.setViewportSize({ width: 390, height: 664 });
  await check(664);
  // Where there is less room, on a small phone or one on its side, Send can still be reached.
  for (const [width, height] of [[320, 640], [640, 320]]) {
    await page.setViewportSize({ width, height });
    await phone.button("Send").scrollIntoViewIfNeeded();
    const place = await phone.button("Send").boundingBox();
    assert.ok(place.y >= 0 && place.y + place.height < height + 1, `Send is at ${place.y} of ${height}`);
    await phone.picture("chat-files-phone-" + width);
  }
  await page.setViewportSize({ width: 320, height: 640 });
  await phone.button("Ask files (4)").click();
  await check(640);
  await phone.picture("chat-files-phone");
  await page.emulateMedia({ colorScheme: "light" });
  await phone.button("Send").tap();
  await phone.questions.waitFor();
  await replies(phone, 1);
  await check(640);
  await phone.picture("chat-files-phone-sent");
  await owner.goTo("New chat");
});

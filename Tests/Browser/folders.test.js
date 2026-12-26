const { assert, workflow } = require("./helper");

const folder = (person, name) => person.chatList.locator("details", { has: person.page.locator("summary", { hasText: new RegExp(`^${name} \\(`) }) });
const inFolder = (person, name) => folder(person, name).getByRole("button").filter({ hasNotText: "Rename or remove" }).allTextContents();

/// Uses the open chat's menu to put it in a folder: an existing one, or a new one with that name.
async function move(person, name, isNew) {
  const { page } = person;
  await page.getByLabel("Chat options").click();
  await person.button("Move to folder").click();
  const dialog = page.getByRole("dialog", { name: "Move to a folder" });
  await dialog.getByRole("combobox", { name: /^Folder/ }).selectOption({ label: isNew ? "New folder" : name });
  if (isNew) await dialog.getByLabel("Folder name").fill(name);
  await person.button("Move", dialog).click();
  await dialog.waitFor({ state: "detached" });
}

workflow("Chats are kept in folders, pinned, archived and restored", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  for (const text of ["Picnic", "Boiler", "Museum"]) {
    await owner.ask(text);
    await owner.text("Hello from the stand-in.").waitFor();
  }
  await move(owner, "Trips", true);
  assert.equal(await page.evaluate(() => document.activeElement.ariaLabel), "Chat options", "the keyboard goes on from the menu");
  await owner.openChat("Picnic");
  await page.getByRole("heading", { level: 1, name: "Picnic" }).waitFor();
  await move(owner, "Trips");
  assert.deepEqual(await inFolder(owner, "Trips"), ["Museum", "Picnic"]);

  // Everything is still there after a reload.
  await owner.reload();
  await folder(owner, "Trips").waitFor();
  assert.deepEqual(await inFolder(owner, "Trips"), ["Museum", "Picnic"]);
  const { body: chats } = await owner.api("GET", "/chats");
  assert.deepEqual(chats.map(({ title, folder }) => [title, folder]), [["Museum", "Trips"], ["Boiler", ""], ["Picnic", "Trips"]]);

  // A pinned or archived chat leaves its folder in the list, and comes back to it.
  await owner.openChat("Picnic");
  await page.getByRole("heading", { level: 1, name: "Picnic" }).waitFor();
  const act = async (name) => { await page.getByLabel("Chat options").click(); await owner.button(name).click(); };
  await act("Pin");
  await owner.chatList.getByRole("heading", { name: "Pinned" }).waitFor();
  assert.deepEqual(await inFolder(owner, "Trips"), ["Museum"]);
  await act("Unpin");
  await owner.chatList.getByRole("heading", { name: "Pinned" }).waitFor({ state: "detached" });
  await act("Archive");
  await owner.button("Restore to continue").waitFor();
  assert.deepEqual(await inFolder(owner, "Trips"), ["Museum"]);
  await owner.button("Restore to continue").click();
  await owner.message.waitFor();
  assert.deepEqual(await inFolder(owner, "Trips"), ["Museum", "Picnic"]);

  // By keyboard: a blank name isn't taken, Escape changes nothing, and a new name moves every chat.
  const edit = page.getByRole("button", { name: "Rename or remove the folder Trips" });
  await edit.press("Enter");
  const dialog = page.getByRole("dialog");
  await dialog.getByLabel("Folder name").fill("   ");
  await page.keyboard.press("Enter");
  await dialog.getByRole("alert").filter({ hasText: "Enter a folder name." }).waitFor();
  await page.keyboard.press("Escape");
  await dialog.waitFor({ state: "detached" });
  assert.deepEqual(await inFolder(owner, "Trips"), ["Museum", "Picnic"]);
  await edit.press("Enter");
  await page.keyboard.type("Days out <b>");
  await page.keyboard.press("Enter");
  await folder(owner, "Days out <b>").waitFor();
  await page.getByRole("button", { name: "Rename or remove the folder Days out" }).click();
  await owner.pressTwice("Remove folder", "Remove it and keep the chats?", page.getByRole("dialog"));
  await folder(owner, "Days out <b>").waitFor({ state: "detached" });
  for (const title of ["Picnic", "Boiler", "Museum"]) assert.equal(await owner.button(title, owner.chatList).count(), 1, title);
  assert.equal(home.provider.requests.length, 3);
});

workflow("A folder's name stays with its owner, also on a shared browser", async (home) => {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  await owner.ask("Birthday");
  await owner.text("Hello from the stand-in.").waitFor();
  await move(owner, "Surprises", true);
  await owner.button("Sign out Sam").click();
  await owner.signInPage.waitFor();
  assert.equal(await owner.page.getByText("Surprises").count(), 0);
  // Kim signs in on the browser Sam used.
  await owner.page.getByLabel("Name", { exact: true }).fill("Kim");
  await owner.page.getByLabel("Password", { exact: true }).fill(kim.password);
  await owner.button("Sign in").click();
  await owner.newChatPage.waitFor();
  assert.equal(await owner.page.getByText(/Surprises|Birthday/).count(), 0);
  await kim.ask("Garden");
  await kim.text("Hello from the stand-in.").waitFor();
  await kim.page.getByLabel("Chat options").click();
  await kim.button("Move to folder").click();
  assert.deepEqual(await kim.page.getByRole("dialog").getByRole("combobox", { name: /^Folder/ }).getByRole("option").allTextContents(), ["No folder", "New folder"]);
});

workflow("Folders fit a small phone", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await owner.ask("Picnic");
  await owner.text("Hello from the stand-in.").waitFor();
  await page.setViewportSize({ width: 320, height: 640 });
  await page.getByLabel("Chat options").click();
  const options = await page.locator(".options").boundingBox();
  assert.ok(options.x >= 0 && options.x + options.width <= 320 && options.y + options.height <= 640, JSON.stringify(options));
  await owner.button("Move to folder").click();
  await page.getByLabel("Folder name").fill("A".repeat(60));
  const dialog = await page.getByRole("dialog").boundingBox();
  assert.ok(dialog.x >= 0 && dialog.x + dialog.width <= 320, JSON.stringify(dialog));
  await owner.button("Move").click();
  await page.getByRole("dialog").waitFor({ state: "detached" });
  await owner.button("Menu").click();
  await owner.button("Picnic", owner.chatList).waitFor();
  assert.ok(await page.evaluate(() => { const list = document.querySelector("nav .list"); return list.scrollWidth <= list.clientWidth && document.documentElement.scrollWidth <= innerWidth; }), "the list fits");
  if (process.env.SCREENSHOTS) await page.screenshot({ path: process.env.SCREENSHOTS + "/folders-phone.png" });
});

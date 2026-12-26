const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { assert, eventually, workflow } = require("./helper");

/// A disposable folder for the backups. Its place is never printed.
async function withFolder(body) {
  const folder = fs.mkdtempSync(path.join(os.tmpdir(), "localgpt_backups_test_with_a_name_too_long_for_a_small_phone_"));
  try { await body(folder); } finally { for (const each of [folder, folder + "-away", folder + "-other"]) fs.rmSync(each, { recursive: true, force: true }); }
}
const files = (folder) => fs.readdirSync(folder).sort();
const part = (person) => person.page.locator("section", { has: person.page.getByRole("heading", { name: "3. Automatic backups" }) });
const plan = async (person) => (await person.api("GET", "/backup/plan")).body.plan;

async function makeCode(owner) {
  await owner.goTo("Backup");
  await part(owner).getByText("Make a backup code first.").waitFor();
  assert.equal(await owner.page.getByLabel("Folder on the home Mac").count(), 0);
  await owner.page.getByLabel("Current password").fill(owner.password);
  await owner.button("Make a backup code").click();
  const code = await owner.page.locator(".recovery").textContent();
  await part(owner).getByText("Automatic backups are off.").waitFor();
  return code;
}

workflow("The owner sets up automatic backups, sees a failure, and turns them off", (home) => withFolder(async (folder) => {
  const owner = await home.furnish();
  const { page } = owner;
  const code = await makeCode(owner);
  const place = page.getByLabel("Folder on the home Mac"), keep = page.getByLabel("Backups to keep, 1 to 60"), often = page.getByLabel("How often");

  // What will be deleted is said before anything is saved.
  await part(owner).getByText("Home keeps the newest 7 backups, which reaches back about 7 days. Each time a new one has been checked, older ones that Home made in this folder are deleted for good.").waitFor();
  await often.selectOption("week");
  await keep.fill("2");
  await part(owner).getByText("keeps the newest 2 backups, which reaches back about 2 weeks.").waitFor();
  await keep.fill("99");
  await part(owner).getByText("Choose how many to keep, from 1 to 60.").waitFor();
  await place.fill(folder);
  await owner.button("Turn on automatic backups").click();
  assert.equal(await plan(owner), undefined, "a number that isn't allowed isn't sent");
  await keep.fill("2");

  // A folder that can't be used.
  await place.fill("Backups");
  await place.press("Enter");
  await part(owner).getByText("Enter the folder’s full path, starting with a slash.").waitFor();
  await place.fill(folder + "-other");
  await place.press("Enter");
  await part(owner).getByText("The backup folder isn’t there.").waitFor();
  assert.equal(await place.inputValue(), folder + "-other", "what was typed stays");
  assert.equal(await plan(owner), undefined);

  await place.fill(folder);
  await place.press("Enter");
  await part(owner).getByText("Every week, keeping the newest 2.").waitFor();
  await part(owner).getByText("on the same disk as the home").waitFor();
  assert.deepEqual(files(folder), [], "saving makes no backup yet");
  // Home saves where a folder behind a link really is.
  const saved = (await plan(owner)).folder;
  assert.equal(fs.realpathSync(saved), fs.realpathSync(folder));

  // By keyboard, and more often than are kept.
  await eventually("the first one", async () => {
    await owner.button("Back up now").press("Enter");
    await part(owner).getByText(/^Kept now \(\d\)$/).waitFor();
    return true;
  });
  await part(owner).getByText(/^Last backup: .*, read back and checked\.$/).waitFor();
  const [first] = files(folder);
  for (const wanted of [2, 2]) {
    const before = (await plan(owner)).kept[0].name;
    await owner.button("Back up now").press("Enter");
    await eventually("a newer one", async () => (await plan(owner)).kept[0].name !== before);
    await part(owner).getByText(`Kept now (${wanted})`).waitFor();
    await eventually("the keyboard is back on the button", () => page.evaluate(() => document.activeElement.textContent === "Back up now"));
  }
  assert.equal(files(folder).length, 2);
  assert.ok(!files(folder).includes(first), "the oldest went");

  // The disk is gone. Nothing is lost, and the page says so once.
  const kept = files(folder);
  fs.renameSync(folder, folder + "-away");
  await owner.button("Back up now").click();
  await part(owner).getByText("The last try failed, and nothing was deleted. The backup folder isn’t there. Connect its disk or choose another folder.").waitFor();
  assert.equal(await part(owner).getByText("The backup folder isn’t there").filter({ visible: true }).count(), 1);
  fs.renameSync(folder + "-away", folder);
  assert.deepEqual(files(folder), kept);
  await owner.reload();
  await owner.goTo("Backup");
  await part(owner).getByText("The last try failed").waitFor();
  await owner.button("Back up now").click();
  await part(owner).getByText("The last try failed").waitFor({ state: "detached" });
  await part(owner).getByText("Kept now (2)").waitFor();

  // Keeping fewer says what goes. Leaving it changes nothing.
  await owner.button("Change", part(owner)).press("Enter");
  assert.equal(await place.inputValue(), saved);
  assert.equal(await often.inputValue(), "week");
  await keep.fill("1");
  await part(owner).getByText("The next backup will delete 2 of the 2 that are there now.").waitFor();
  await place.fill(folder + "-other");
  await part(owner).getByText("Backups in the earlier folder stay there, and Home no longer deletes them.").waitFor();
  await owner.button("Cancel", part(owner)).press("Enter");
  assert.equal((await plan(owner)).keep, 2);

  // A small phone.
  await page.setViewportSize({ width: 320, height: 640 });
  const wide = () => page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; });
  await part(owner).getByText("Kept now (2)").click();
  assert.equal(await wide(), 0, "it fits");
  await owner.button("Change", part(owner)).click();
  assert.equal(await wide(), 0, "the form fits");
  await owner.button("Cancel", part(owner)).click();

  await owner.pressTwice("Turn off", "Turn off automatic backups?", part(owner));
  await part(owner).getByText("Automatic backups are off.").waitFor();
  assert.equal(await plan(owner), undefined);
  assert.equal(files(folder).length, 2, "the files stay");
  await owner.goTo("Usage and activity");
  await owner.text("Sam turned off automatic backups").waitFor();
  for (const secret of [code, path.basename(folder)]) {
    assert.ok(!home.server.output.includes(secret), "the server printed something private");
    assert.equal(await page.getByText(secret).count(), 0, "the activity shows something private");
  }
}));

workflow("Automatic backups are the owner's alone and end when someone takes over", (home) => withFolder(async (folder) => {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  await owner.button("Make admin", owner.personRow("Kim")).click();
  await owner.button("Make member", owner.personRow("Kim")).waitFor();
  await makeCode(owner);
  await owner.page.getByLabel("Folder on the home Mac").fill(folder);
  await owner.button("Turn on automatic backups").click();
  await part(owner).getByText("Every day, keeping the newest 7.").waitFor();
  await owner.button("Back up now").click();
  await part(owner).getByText("Kept now (1)").waitFor();

  await kim.reload();
  await kim.button("People").waitFor();
  assert.equal(await kim.button("Backup").count(), 0, "an admin has no such page");
  for (const [method, where, body] of [["GET", "", undefined], ["PUT", "", { folder, every: "day", keep: 1 }], ["DELETE", "", undefined], ["POST", "/run", {}]]) {
    assert.equal((await kim.api(method, "/backup/plan" + where, body)).status, 403);
  }

  const { body: { code } } = await owner.api("POST", "/recovery", { current: owner.password });
  await kim.goTo("Your account");
  await kim.page.getByLabel("Recovery code").fill(code);
  await kim.pressTwice("Become the owner", "Take over as owner?");
  await kim.button("Backup").waitFor();
  await kim.goTo("Backup");
  await part(kim).getByText("Make a backup code first.").waitFor();
  assert.equal(await kim.page.getByText(path.basename(folder)).count(), 0, "the earlier owner's folder isn't shown");
  assert.equal(await plan(kim), undefined);
  assert.equal(files(folder).length, 1, "the files stay");

  // The earlier owner's page is still open. It can't do anything any more, and it goes.
  await owner.newChatPage.waitFor({ timeout: 25_000 });
  assert.equal(await owner.button("Backup").count(), 0);
  assert.equal((await owner.api("POST", "/backup/plan/run", {})).status, 403);
}));

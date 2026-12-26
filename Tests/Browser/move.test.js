const { assert, workflow } = require("./helper");

workflow("The preview of a move shows counts, limits and ways back, and moves nothing", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await owner.goTo("Backup");
  await owner.button("Preview the move").press("Enter");
  const title = page.getByRole("heading", { name: "Preview. Nothing has been moved" });
  await title.waitFor();
  assert.equal(await title.evaluate((node) => node === document.activeElement), true);
  const rows = await page.getByRole("table").getByRole("row").evaluateAll((rows) => rows.map((row) => [...row.children].map((cell) => cell.textContent)));
  // The same numbers as in DesktopSample.
  assert.deepEqual(rows, [["What", "Found", "Already here", "To add"], ["Chats", "4", "0", "4"], ["Files", "2", "1", "1"], ["Facts", "1", "0", "1"],
    ["Digests", "1", "0", "1"], ["Schedules", "1", "0", "1"], ["Digest results", "1", "0", "1"]]);
  const words = await page.locator("div.panel").textContent();
  for (const part of ["To your own account, Sam.", "Schedules would start paused", "2 chats with OpenAI could be read", "1 chat with NVIDIA", "Provider keys are never moved",
    "1 question never got an answer", "1 digest result couldn’t be read", "localGPT.app keeps all its data"]) assert.ok(words.includes(part), part);
  assert.ok(!/kayak|lighthouse|Lake week|Shed code|sample-model|desktop-app/.test(words), "nothing from the data itself");
  if (process.env.SCREENSHOTS) await page.screenshot({ path: process.env.SCREENSHOTS + "/move.png", fullPage: true });
  await owner.button("Close preview").press("Enter");
  assert.equal(await title.count(), 0);
  assert.equal(await owner.button("Preview the move").evaluate((node) => node === document.activeElement), true);

  assert.deepEqual((await owner.api("GET", "/chats")).body, []);
  assert.equal(await owner.chatList.getByRole("button").count(), 0);
  await owner.goTo("Files and facts");
  await owner.text("Nothing here yet.").waitFor();
  assert.equal(home.provider.requests.length, 0);
}, { desktop: true });

workflow("A cancelled or failed preview leaves the page as it was", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await page.setViewportSize({ width: 320, height: 640 });
  await owner.goTo("Backup");
  let release;
  const held = new Promise((done) => { release = done; });
  await page.route("**/api/migration/preview", async (route) => { await held; await route.continue(); });
  await owner.button("Preview the move").click();
  await owner.text("Reading localGPT.app’s data…").waitFor();
  await owner.button("Cancel").press("Enter");
  assert.equal(await owner.button("Preview the move").evaluate((node) => node === document.activeElement), true);
  const answer = page.waitForResponse("**/api/migration/preview");
  release();
  await answer;
  await page.waitForTimeout(200);
  assert.equal(await page.getByRole("table").count(), 0, "a late answer isn't shown");
  await page.unroute("**/api/migration/preview");

  await page.route("**/api/migration/preview", (route) => route.abort());
  await owner.button("Preview the move").click();
  await owner.alert.filter({ hasText: "isn’t answering" }).waitFor();
  await page.unroute("**/api/migration/preview");
  await owner.button("Preview the move").click();
  await page.getByRole("table").waitFor();
  assert.equal(await owner.alert.count(), 0);
  assert.ok((await page.getByRole("table").boundingBox()).y < 400, "the preview is in view");
  assert.ok(await page.evaluate(() => {
    const scroll = document.querySelector(".scroll"), table = document.querySelector("table").getBoundingClientRect();
    return scroll.scrollWidth <= scroll.clientWidth && table.right <= innerWidth;
  }), "it fits a small phone");
  if (process.env.SCREENSHOTS) await page.screenshot({ path: process.env.SCREENSHOTS + "/move-phone.png" });
}, { desktop: true });

workflow("Only an owner whose server has localGPT.app data is offered a preview", async (home) => {
  const owner = await home.furnish();
  await owner.goTo("Backup");
  assert.equal(await owner.page.getByText("Move from localGPT.app").count(), 0);
  const kim = await home.member(owner);
  assert.equal((await kim.api("POST", "/migration/preview", {})).status, 403);
  assert.equal((await owner.api("POST", "/migration/preview", { folder: home.server.folder })).status, 404);
});

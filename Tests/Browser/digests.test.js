const { assert, eventually, workflow } = require("./helper");

workflow("A digest runs by hand and once on schedule with the browser closed", async (home) => {
  const owner = await home.person("Sam");
  await owner.createHome();
  await owner.addFile("Week.md", "# Week\n- [x] order cables\n- [ ] renew permit\n- [ ] call the school\n");
  await owner.goTo("Digests");
  const { page } = owner;
  await page.getByLabel("Name", { exact: true }).fill("Open items");
  await page.getByRole("checkbox", { name: /Week/ }).check();
  await owner.button("Save digest").click();
  await owner.button("Run now").click();
  await owner.text("renew permit").waitFor();
  assert.equal(await page.getByText("order cables").count(), 0, "finished items are left out");

  await owner.button("Schedule").click();
  await page.getByRole("combobox", { name: /^Run/ }).selectOption("soon");
  await owner.button("Save schedule").click();
  await owner.text("Next:").waitFor();
  const session = await owner.session();
  await page.goto("about:blank");
  const runs = async () => (await owner.api("GET", "/digests", undefined, session)).body.runs.filter((run) => run.scheduled).length;
  await eventually("the scheduled run", async () => await runs() === 1, 45_000);

  // A crash and a restart don't run it again. The server looks for due runs every few seconds.
  await home.server.kill();
  await home.server.start();
  await page.goto(home.server.origin);
  await owner.goTo("Digests");
  await owner.text("Scheduled for").waitFor();
  await page.waitForTimeout(6000);
  assert.equal(await runs(), 1);
  assert.equal(home.provider.requests.length, 0, "digests send nothing");
});

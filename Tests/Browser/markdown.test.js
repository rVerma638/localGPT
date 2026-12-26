const { assert, workflow } = require("./helper");

workflow("A hostile reply shows as text and runs nothing", async (home) => {
  const owner = await home.furnish();
  await owner.ask("Show it [markdown]");
  await owner.text("The end.").waitFor();
  const { page } = owner;
  const main = page.getByRole("main");
  for (let round = 0; round < 2; round++) {
    assert.equal(await page.evaluate(() => window.hacked), undefined);
    assert.equal(await main.locator("img, script, iframe, a[href^='javascript'], a[href^='data']").count(), 0);
    await main.getByRole("table").waitFor();
    assert.equal(await main.getByRole("link").count(), 1);
    assert.match(await main.getByRole("link").getAttribute("rel"), /noopener/);
    // The same reply, now from the saved chat.
    await owner.reload();
    await owner.openChat("Show it [markdown]");
    await owner.text("The end.").waitFor();
  }
});

const { assert, workflow } = require("./helper");

for (const stage of [false, true]) {
  workflow(stage ? "Stage says on every page that it isn't the real Home" : "The real Home shows its version and no Stage mark", async (home) => {
    const owner = await home.person("Sam");
    const stranger = await home.person("Stranger");
    const mark = ({ page }) => page.evaluate(() => {
      const card = document.querySelector(".gate > div");
      return { stripe: getComputedStyle(document.body, "::before").height, words: card && getComputedStyle(card, "::before").content };
    });
    await stranger.page.goto(home.server.origin);
    await stranger.heading("Finish setting up").waitFor();
    const gate = await mark(stranger);
    assert.equal(gate.stripe === "4px", stage);
    assert.equal(/not your real Home/.test(gate.words), stage);
    await owner.createHome();
    assert.equal((await mark(owner)).stripe === "4px", stage);
    await owner.goTo("Your account");
    const name = stage ? "localGPT Home Stage" : "localGPT Home";
    await owner.text(`${name} 1.2.3`).waitFor();
    assert.equal(await owner.page.title(), `Your account · ${name}`);
  }, stage ? { env: { HOME_TEST_STAGE: "1" } } : undefined);
}

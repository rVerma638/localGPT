const { assert, eventually, workflow } = require("./helper");

const day = (page, days) => page.evaluate((days) => {
  const date = new Date(Date.now() + days * 86400000);
  return [date.getFullYear(), String(date.getMonth() + 1).padStart(2, "0"), String(date.getDate()).padStart(2, "0")].join("-");
}, days);

workflow("Filters narrow the chats, alone and with words, and clear again", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await owner.goTo("Providers and models");
  await owner.turnOnModel(/^Family Small/);
  await owner.ask("Boiler noise");
  await owner.text("Hello from the stand-in.").waitFor();
  await owner.goTo("New chat");
  await page.getByRole("combobox", { name: "Model" }).selectOption({ label: await page.getByRole("option", { name: /^Family Small/ }).textContent() });
  for (const text of ["Boiler reset", "Picnic"]) {
    await owner.send(text);
    await owner.text("Hello from the stand-in.").waitFor();
    await owner.goTo("New chat");
  }
  const found = page.locator(".found"), titles = () => found.getByRole("button").locator("span").allTextContents();
  const shows = (expected) => eventually(`the results are ${expected}`, async () => await found.isVisible() && JSON.stringify(await titles()) === JSON.stringify(expected));
  const filters = page.locator(".filters > summary"), nav = page.locator("nav");

  await filters.press("Enter");
  const model = nav.getByRole("combobox", { name: /^Model/ });
  const small = await model.getByRole("option", { name: /^Family Small/ }).getAttribute("value");
  await model.selectOption(small);
  await shows(["Picnic", "Boiler reset"]);
  assert.equal(await filters.textContent(), "Filters (1 on)");
  assert.equal(await owner.chatList.isVisible(), false);
  await page.getByLabel("Search chats").fill("boiler");
  await shows(["Boiler reset"]);
  await page.getByLabel("Written from").fill(await day(page, 0));
  await page.getByLabel("Written until").fill(await day(page, 0));
  await shows(["Boiler reset"]);
  await page.getByLabel("Written until").fill(await day(page, -1));
  await owner.text("The first day is after the last one.").waitFor();
  await page.getByLabel("Written from").fill("");
  await owner.text("No chats have these words with these filters.").waitFor();
  await page.getByLabel("Search chats").press("Escape");
  await owner.text("No chats match these filters.").waitFor();

  // Clearing brings the list back as it was, and the keyboard stays with the filters.
  await owner.button("Clear filters").press("Enter");
  await owner.chatList.waitFor();
  assert.equal(await found.isVisible(), false);
  assert.equal(await filters.textContent(), "Filters");
  assert.equal(await model.evaluate((node) => node === document.activeElement), true);
  assert.deepEqual(await owner.chatList.getByRole("button").allTextContents(), ["Picnic", "Boiler reset", "Boiler noise"]);
  await model.selectOption(small);
  await shows(["Picnic", "Boiler reset"]);
  await found.getByRole("button", { name: "Boiler reset" }).press("Enter");
  await page.getByRole("heading", { level: 1, name: "Boiler reset" }).waitFor();
});

workflow("Filters fit a small phone and offer only one's own models", async (home) => {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  await owner.ask("Birthday surprise");
  await owner.text("Hello from the stand-in.").waitFor();
  const { page } = kim;
  await page.setViewportSize({ width: 320, height: 640 });
  await kim.button("Menu").click();
  await page.locator(".filters > summary").click();
  assert.deepEqual(await page.locator(".filters option").allTextContents(), ["Any model"]);
  await page.getByLabel("Written from").fill(await day(page, -7));
  await kim.text("No chats match these filters.").waitFor();
  const outside = await page.evaluate(() => {
    const { right } = document.querySelector("nav").getBoundingClientRect();
    return [...document.querySelectorAll(".filters *")].filter((node) => node.offsetWidth && node.getBoundingClientRect().right > right).map((node) => node.outerHTML.slice(0, 80));
  });
  assert.deepEqual(outside, []);
  if (process.env.SCREENSHOTS) await page.screenshot({ path: process.env.SCREENSHOTS + "/filters-phone.png" });
  await kim.button("Sign out Kim").scrollIntoViewIfNeeded();
  await kim.button("Clear filters").click();
  assert.equal(await page.locator(".found").isVisible(), false);
});

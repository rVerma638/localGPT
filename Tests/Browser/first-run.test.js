// The owner's first steps on New chat while no model is on (#143). Made-up people and a stand-in provider only.
const { KEY, assert, eventually, sleep, workflow } = require("./helper");

const steps = (person) => person.page.getByRole("region", { name: "Two ways to start" });
const wide = (page) => page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; });
const focused = (page) => page.evaluate(() => document.activeElement?.textContent ?? "");
/// Moves the keyboard forward until `label` has it, and fails if that takes more than a few presses.
async function tabTo(page, label) {
  for (let presses = 0; presses < 40; presses++) {
    await page.keyboard.press("Tab");
    if (await focused(page) === label) return;
  }
  throw new Error(`The keyboard never reached ${label}`);
}

workflow("With no model on, the owner gets first steps that choose and send nothing, by keyboard too", async (home) => {
  const owner = await home.person("Sam");
  const outside = [];
  home.provider.server.on("request", (request) => outside.push(request.url));
  await owner.createHome();
  await owner.button("New chat").click();
  await owner.text("No models yet").waitFor();
  await steps(owner).waitFor();
  assert.equal(await owner.button("Add a provider").count(), 1, "the step is offered once");
  assert.equal(await owner.button("Try the offline demo").count(), 1, "the demo is offered once");
  await sleep(300);
  assert.equal(await owner.message.count(), 0, "nothing starts by itself");
  assert.deepEqual((await owner.api("GET", "/models")).body, [], "no model was turned on");
  assert.deepEqual((await owner.api("GET", "/chats")).body, [], "no chat was started");

  // The demo, only when pressed, and back to the same steps.
  await tabTo(owner.page, "Try the offline demo");
  await owner.page.keyboard.press("Enter");
  await owner.heading("Offline demo").waitFor();
  await owner.button("Leave the demo").press("Enter");
  await steps(owner).waitFor();

  // Providers and models, from the first step.
  await tabTo(owner.page, "Add a provider");
  await owner.page.keyboard.press("Enter");
  await owner.page.getByRole("main").getByRole("heading", { name: "Providers and models", exact: true }).waitFor();
  await owner.button("New chat").click();
  await steps(owner).waitFor();

  // Hidden by keyboard, with the keyboard left somewhere it can go on from.
  await tabTo(owner.page, "Hide these steps");
  await owner.page.keyboard.press("Enter");
  await steps(owner).waitFor({ state: "detached" });
  await eventually("the page heading has the keyboard", () => owner.page.evaluate(() => document.activeElement?.tagName === "H1"));
  await owner.button("Add a provider").waitFor();
  await owner.button("Try the offline demo").waitFor();

  // It stays hidden after a reload, and comes back for a new session.
  await owner.reload();
  await owner.button("New chat").click();
  await owner.text("No models yet").waitFor();
  assert.equal(await steps(owner).count(), 0, "still hidden after a reload");
  await owner.button("Sign out Sam").click();
  await owner.signInPage.waitFor();
  await owner.signIn();
  await owner.button("New chat").click();
  await steps(owner).waitFor();
  assert.deepEqual(outside, [], "nothing went to a provider");
});

workflow("The first steps fit a 320-pixel screen", async (home) => {
  const owner = await home.person("Sam", { viewport: { width: 320, height: 640 } });
  await owner.createHome();
  // On a narrow screen New chat is behind the menu.
  const menu = owner.button(/^Menu( \d+ new)?$/);
  if (await menu.isVisible()) await menu.click();
  await owner.button("New chat").click();
  await steps(owner).waitFor();
  for (const label of ["Add a provider", "Try the offline demo", "Hide these steps"]) {
    const button = owner.button(label);
    await button.scrollIntoViewIfNeeded();
    const box = await button.boundingBox();
    assert.ok(box.height >= 40, `${label} is ${box.height} pixels high`);
    assert.ok(box.x >= 0 && box.x + box.width <= 320, `${label} is inside the screen`);
  }
  assert.equal(await wide(owner.page), 0, "nothing runs off the side");
  await owner.picture("first-run-320");
});

workflow("Only the owner sees the first steps, and they go once a model is on", async (home) => {
  const owner = await home.person("Sam");
  await owner.createHome();
  const kim = await home.member(owner);
  await kim.button("New chat").click();
  await kim.text("Ask an admin to turn on a model.").waitFor();
  assert.equal(await steps(kim).count(), 0, "a member doesn't get them");
  assert.equal(await kim.button("Add a provider").count(), 0);

  // Hiding them for the owner changes nothing for the member, and the other way round.
  await owner.button("New chat").click();
  await owner.button("Hide these steps").click();
  await steps(owner).waitFor({ state: "detached" });
  await kim.reload();
  await kim.text("Ask an admin to turn on a model.").waitFor();
  assert.equal(await steps(kim).count(), 0);

  // With a model on, New chat is the usual one for the owner.
  await owner.goTo("Providers and models");
  await owner.tryProvider(KEY);
  await owner.turnOnModel();
  await owner.goTo("New chat");
  assert.equal(await steps(owner).count(), 0);
});

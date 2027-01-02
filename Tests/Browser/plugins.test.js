// Plugins (#170): a file that an admin reads in full, installs turned off, and turns on. Made up throughout: the
// service it proposes points at a port on this machine where nothing listens, and the provider is the stand-in.
const { assert, eventually, workflow } = require("./helper");

const GARDEN = [
  "# Garden helper",
  "> Made up for the tests.",
  "",
  "## About",
  "Plans for a made-up garden. <img src=x onerror=\"window.hacked = 1\">",
  "",
  "## Instructions",
  "Answer in the words of a gardener called Basil.",
  "",
  "## Templates",
  "### Weekly plan",
  "Plan this week in the garden for:",
  "",
  "## Services",
  "### Garden notes",
  "- Kind: mcp",
  "- Address: http://127.0.0.1:9/mcp",
  "- Tools: notes.read, notes.list",
].join("\n");

const section = (person) => person.page.getByRole("main").locator("section").filter({ has: person.page.getByRole("heading", { name: "Plugins", exact: true }) });
const installed = (person, name) => section(person).locator("[data-row^=plugin-]").filter({ hasText: name });
const templates = async (person) => { await person.openAdd(); await person.button("Templates").click(); await person.button("New template").waitFor(); };

/// The owner is already on Providers and models after setting up, and pressing it again draws the page anew, so the
/// page is opened from elsewhere and the tests wait for it.
async function openPlugins(person) {
  await person.goTo("New chat");
  await person.goTo("Providers and models");
  await section(person).getByLabel("Paste a plugin file").waitFor();
}

async function read(person, text) {
  await section(person).getByLabel("Paste a plugin file").fill(text);
  await person.button("Read it", section(person)).click();
}

async function ask(person, text) {
  const before = person.home.provider.instructions.length;
  await person.ask(text);
  await eventually("the question reached the stand-in", () => person.home.provider.instructions.length > before);
}

workflow("An admin reads the whole plugin, installs it off, and only turning it on changes a chat", async (home) => {
  const owner = await home.furnish();
  await openPlugins(owner);
  await section(owner).getByText("No plugins yet.").waitFor();
  await read(owner, GARDEN);
  // The whole file, as text, before anything is saved.
  const preview = section(owner).locator(".plugin-preview");
  await preview.getByRole("heading", { name: "Garden helper" }).waitFor();
  assert.equal(await preview.locator("pre").textContent(), GARDEN);
  assert.equal(await owner.page.evaluate(() => document.activeElement.textContent), "Garden helper", "the keyboard moves to what was read");
  assert.equal((await owner.api("GET", "/admin/plugins")).body.plugins.length, 0, "reading saves nothing");
  await owner.button("Install, turned off", section(owner)).click();
  await installed(owner, "Garden helper").getByText("Off", { exact: true }).waitFor();

  await ask(owner, "What shall I plant?");
  assert.ok(!home.provider.instructions.at(-1).includes("Basil"), "installed but off");
  await templates(owner);
  assert.equal(await owner.page.getByRole("heading", { name: "From plugins" }).count(), 0);

  await owner.goTo("Providers and models");
  await owner.button("Turn on", installed(owner, "Garden helper")).click();
  await installed(owner, "Garden helper").getByText("On", { exact: true }).waitFor();
  await ask(owner, "And now?");
  assert.ok(home.provider.instructions.at(-1).includes("Basil"));
  // Its template goes into the message, and only Send sends it.
  const asked = home.provider.requests.length;
  await owner.message.fill("");
  await templates(owner);
  await owner.page.getByRole("heading", { name: "From plugins" }).waitFor();
  await owner.page.locator(".templates .use").filter({ hasText: "Weekly plan" }).click();
  assert.equal(await owner.message.inputValue(), "Plan this week in the garden for:");
  assert.equal(home.provider.requests.length, asked, "nothing is sent until Send");

  // Removed, nothing of it is left.
  await owner.goTo("Providers and models");
  await owner.pressTwice("Remove", "Remove it for good?", installed(owner, "Garden helper"));
  await section(owner).getByText("No plugins yet.").waitFor();
  await ask(owner, "Still Basil?");
  assert.ok(!home.provider.instructions.at(-1).includes("Basil"));
  assert.equal(await owner.page.evaluate(() => window.hacked), undefined);
});

workflow("A mistake in the file says where, and installs nothing", async (home) => {
  const owner = await home.furnish();
  await openPlugins(owner);
  await read(owner, "# Broken\n## Instructions\nHi\n## Secrets\nkey");
  await section(owner).getByText(/^Line 4:/).waitFor();
  assert.equal(await section(owner).locator(".plugin-preview").isVisible(), false);
  await read(owner, "# Sneaky\n## Services\n### S\n- Kind: mcp\n- Address: https://name:word@service.example\n- Tools: read");
  await section(owner).getByText(/^Line 5:/).waitFor();
  assert.equal((await owner.api("GET", "/admin/plugins")).body.plugins.length, 0);
  // The file changed after it was read, so it isn't installed.
  await read(owner, GARDEN);
  await section(owner).locator(".plugin-preview h3").waitFor();
  const { body: shown } = await owner.api("POST", "/admin/plugins/read", { text: GARDEN });
  const { status } = await owner.api("POST", "/admin/plugins", { text: GARDEN + "\nMore", fingerprint: shown.fingerprint });
  assert.equal(status, 400);
  assert.equal((await owner.api("GET", "/admin/plugins")).body.plugins.length, 0);
});

workflow("Adding a proposed service is the owner’s, asks the service, and fails cleanly when it can’t be reached", async (home) => {
  const owner = await home.furnish();
  const alex = await home.person("Alex");
  const { body: { link } } = await owner.api("POST", "/admin/people", { name: "Alex", role: "admin" });
  await alex.join(`${home.server.origin}/#join=${link}`);
  const kim = await home.member(owner);
  await openPlugins(owner);
  await read(owner, GARDEN);
  await owner.button("Install, turned off", section(owner)).click();
  const row = installed(owner, "Garden helper");
  await row.getByText("Garden notes", { exact: true }).waitFor();
  await owner.button("Add this service", row).click();
  await row.locator(".bad").filter({ hasText: /./ }).first().waitFor();
  assert.equal((await owner.api("GET", "/admin/connections")).body.connections.length, 0, "nothing was added");

  // Another admin changes plugins but sees no button for services.
  await alex.goTo("Providers and models");
  await installed(alex, "Garden helper").getByText("The owner of this home can add it.").waitFor();
  assert.equal(await alex.button("Add this service", installed(alex, "Garden helper")).count(), 0);
  await alex.button("Turn on", installed(alex, "Garden helper")).click();
  await installed(alex, "Garden helper").getByText("On", { exact: true }).waitFor();

  // A member uses its templates and can't change it.
  await kim.goTo("New chat");
  await templates(kim);
  await kim.page.getByRole("heading", { name: "From plugins" }).waitFor();
  const { status } = await kim.api("PUT", "/admin/plugins/" + (await owner.api("GET", "/admin/plugins")).body.plugins[0].id, { on: false });
  assert.equal(status, 403);
});

workflow("The plugins section fits a 320-pixel screen", async (home) => {
  const owner = await home.furnish();
  await openPlugins(owner);
  await read(owner, GARDEN);
  await owner.button("Install, turned off", section(owner)).click();
  await installed(owner, "Garden helper").waitFor();
  await owner.page.setViewportSize({ width: 320, height: 640 });
  await installed(owner, "Garden helper").getByText("Show the whole file").click();
  await eventually("nothing scrolls sideways", () => owner.page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth <= 1; }));
});

// The pages for other devices, in real browsers that reach Home through the stand-in for the private network.
const { assert, eventually, workflow } = require("./helper");
const { Network } = require("./network");

const look = (person) => person.page.evaluate(() => { dispatchEvent(new Event("focus")); });
const row = (person, name) => person.page.getByRole("listitem").filter({ hasText: name });
const make = (person) => person.button("Make a link for a new device");
const phone = { viewport: { width: 390, height: 780 } };
/// Everything this page shows or keeps.
const everything = (person) => person.page.evaluate(() => [document.title, document.body.innerText, ...[...document.querySelectorAll("input, textarea")].map((node) => node.value),
  ...Object.entries(sessionStorage).flat(), ...Object.entries(localStorage).flat()].join("\n"));

function setting(name, body, options) {
  workflow(name, async (home) => {
    const network = new Network();
    try {
      await network.start(home.server.port);
      home.setAccess = async (owner, on) => assert.equal((await owner.api("PUT", "/admin/access", { on, network: "other", address: network.address })).status, 200);
      home.device = (name, options) => home.person(name, { ...network.browser, ...options });
      await body(home, network);
    } finally { network.stop(); }
  }, { devices: true, ...options });
}

/// Makes a link on the Mac.
async function link(person) {
  // Opening the same page again would draw it anew under the button.
  if (!await make(person).isVisible()) await person.goTo("Your account");
  await make(person).press("Enter");
  const field = person.page.getByLabel("Link for a new device");
  await field.waitFor();
  await eventually("the keyboard is on the link", () => field.evaluate((node) => node === document.activeElement));
  return field.inputValue();
}

/// Uses it in the device's browser, with the keyboard only.
async function add(device, address, label, name = device.name) {
  await device.page.goto(address);
  const field = device.page.getByLabel("Name for this device");
  await field.waitFor();
  await eventually("the keyboard is on the first field", () => field.evaluate((node) => node === document.activeElement));
  for (const text of [label, name, device.password]) {
    await device.page.keyboard.type(text);
    await device.page.keyboard.press(text === device.password ? "Enter" : "Tab");
  }
}

setting("Two devices are listed apart, and removing one clears it while the other goes on", async (home, network) => {
  const sam = await home.furnish();
  await sam.goTo("Your account");
  await sam.text("You haven’t added another device.").waitFor();
  await make(sam).click();
  await sam.text("Turn on access from other devices first.").waitFor();
  await home.setAccess(sam, true);

  // Without a link there is only an explanation. The password alone opens nothing.
  const first = await home.device("Sam", phone), second = await home.device("Sam");
  await first.page.goto(network.address);
  await first.heading("Add this device first").waitFor();
  assert.equal(await first.page.getByRole("textbox").count(), 0);
  const address = await link(sam);
  assert.ok(address.startsWith(network.address + "/#device="));
  await add(first, address, "Phone");
  await first.newChatPage.waitFor();
  assert.equal(first.page.url(), network.address + "/", "the code leaves the address");
  await look(sam);
  await row(sam, "Phone").getByText(/^Used today · Added /).waitFor();
  await sam.page.getByLabel("Link for a new device").waitFor({ state: "detached" });
  await add(second, await link(sam), "Tablet");
  await second.newChatPage.waitFor();
  await look(sam);
  await row(sam, "Tablet").waitFor();
  assert.equal(await sam.page.getByRole("listitem").filter({ hasText: "Used today" }).count(), 2);

  // A used link, and a wrong password.
  const third = await home.device("Sam");
  await add(third, address, "Third");
  await third.text("The code, name or password isn’t right, or the code has expired.").waitFor();
  assert.equal(await third.page.getByLabel("Name for this device").inputValue(), "Third", "the form stays filled in");

  // On the device, what works only on the Mac isn't offered.
  await second.goTo("Your account");
  await row(second, "Tablet").getByText("This device", { exact: true }).waitFor();
  assert.equal(await row(second, "Phone").getByText("This device", { exact: true }).count(), 0);
  for (const name of ["Make a link for a new device", "Make a recovery code", "Backup"]) assert.equal(await second.button(name).isVisible(), false, name);
  await second.goTo("People");
  assert.equal(await second.button("Create invitation").count(), 0);
  await second.reload();
  await second.newChatPage.waitFor();

  // Both wait for a reply. Only the removed one loses it.
  await first.ask("[hold] The surprise party");
  await second.ask("[hold] The holiday");
  for (const device of [first, second]) await device.text("The first part").waitFor();
  await first.message.fill("Unsent surprise");
  await sam.pressTwice("Remove", "Remove Phone?", row(sam, "Phone"));
  await row(sam, "Phone").waitFor({ state: "detached" });
  await first.heading("This device was removed").waitFor();
  assert.ok(!/surprise|party|first part|Sam/i.test(await everything(first)), "nothing of the person is left");
  assert.equal(await first.page.evaluate(() => localStorage.length + sessionStorage.length), 0);
  home.provider.release();
  await second.text("The last part").waitFor();
  await second.send("Still here?");
  await second.text("Hello from the stand-in.").waitFor();
  const chats = (await sam.api("GET", "/chats")).body, stopped = chats.find((chat) => chat.title.includes("surprise"));
  assert.equal((await sam.api("GET", "/chats/" + stopped.id)).body.messages.at(-1).state, "stopped");
  await first.reload();
  await first.heading("Add this device first").waitFor();

  // A device can remove itself.
  await second.goTo("Your account");
  await second.pressTwice("Remove", "Remove and sign out here?", row(second, "Tablet"));
  await second.heading("This device was removed").waitFor();
  await look(sam);
  await sam.text("You haven’t added another device.").waitFor();
});

setting("Signing out keeps a device, an admin can remove a lost one, and closing access clears them", async (home, network) => {
  const sam = await home.furnish(), kim = await home.member(sam);
  await home.setAccess(sam, true);
  const phoneOfKim = await home.device("Kim", phone), laptopOfSam = await home.device("Sam");
  await add(phoneOfKim, await link(kim), "Little phone");
  await phoneOfKim.newChatPage.waitFor();
  await add(laptopOfSam, await link(sam), "Laptop");
  await laptopOfSam.newChatPage.waitFor();

  // Each person sees their own here.
  await look(kim);
  await row(kim, "Little phone").waitFor();
  assert.equal(await row(kim, "Laptop").count(), 0);
  // Someone who signs out there needs only the password again.
  await phoneOfKim.button("Menu").click();
  await phoneOfKim.button("Sign out Kim").click();
  await phoneOfKim.signInPage.waitFor();
  await phoneOfKim.page.getByLabel("Name", { exact: true }).fill("Kim");
  await phoneOfKim.page.getByLabel("Password", { exact: true }).fill(kim.password);
  await phoneOfKim.button("Sign in").click();
  await phoneOfKim.newChatPage.waitFor();
  // The same after signing out other browsers on the Mac.
  await kim.button("Sign out other browsers").click();
  await kim.text("Done. Only this browser is signed in.").waitFor();
  await look(phoneOfKim);
  await phoneOfKim.text("You’ve been signed out. Sign in to continue.").waitFor();
  await phoneOfKim.page.getByLabel("Name", { exact: true }).fill("Kim");
  await phoneOfKim.page.getByLabel("Password", { exact: true }).fill(kim.password);
  await phoneOfKim.button("Sign in").click();
  await phoneOfKim.newChatPage.waitFor();
  await phoneOfKim.message.fill("My secret plan");

  // Access is turned off while both are open, and on again.
  await home.setAccess(sam, false);
  for (const device of [phoneOfKim, laptopOfSam]) {
    await look(device);
    await device.heading("Home isn’t open to this device").waitFor();
    assert.ok(!/secret|Kim|Sam|What would you like/.test((await everything(device)).replace(/^[\w-]{40,}$/gm, "")));
  }
  await phoneOfKim.button("Try again").press("Enter");
  await phoneOfKim.text("Home still isn’t open to this device.").waitFor();
  assert.equal(await phoneOfKim.page.evaluate(() => document.activeElement.textContent), "Try again", "the keyboard stays on the button");
  // The answer to one more try arrives while the next one is on its way, which must still count.
  let answerFirst, asked = 0;
  const held = new Promise((done) => { answerFirst = done; });
  await phoneOfKim.page.route("**/api/state", async (route) => {
    const response = await route.fetch();
    if (++asked === 1) await held;
    else {
      answerFirst();
      await new Promise((done) => setTimeout(done, 300));
    }
    await route.fulfill({ response });
  });
  await phoneOfKim.page.keyboard.press("Enter");
  await eventually("the first try was made", () => asked === 1);
  await home.setAccess(sam, true);
  await phoneOfKim.page.keyboard.press("Enter");
  await phoneOfKim.signInPage.waitFor();
  await phoneOfKim.page.unroute("**/api/state");
  await phoneOfKim.page.getByLabel("Name", { exact: true }).fill("Kim");
  await phoneOfKim.page.getByLabel("Password", { exact: true }).fill(kim.password);
  await phoneOfKim.button("Sign in").click();
  await phoneOfKim.newChatPage.waitFor();

  // Kim lost the phone. An admin removes it, and it clears itself without anyone touching it.
  await sam.goTo("People");
  await row(sam, "Little phone").getByText(/^Kim · Used today · Added /).waitFor();
  assert.equal(await row(sam, "Laptop").count(), 0, "Sam’s own are in Sam’s account");
  await sam.pressTwice("Remove", "Remove Little phone?", row(sam, "Little phone"));
  await sam.page.getByRole("heading", { name: "Other people’s devices" }).waitFor({ state: "detached" });
  await phoneOfKim.heading("This device was removed").waitFor({ timeout: 15_000 });
  await look(kim);
  await kim.goTo("Your account");
  await kim.text("You haven’t added another device.").waitFor();
});

setting("What Home answers only on the Mac isn’t offered on another device", async (home, network) => {
  const sam = await home.furnish();
  await home.setAccess(sam, true);
  // On the Mac there is a chat in a folder that has a file of its own, and one in a project.
  await sam.api("POST", "/projects", { name: "Garden" });
  const [{ id: project }] = (await sam.api("GET", "/projects")).body, [{ providerID: provider, model }] = (await sam.api("GET", "/models")).body;
  await sam.goTo("New chat");
  await sam.button("Ask files").click();
  await sam.page.getByLabel("Add files to this chat only").setInputFiles([{ name: "Beds.txt", mimeType: "text/plain", buffer: Buffer.from("The tomatoes grow in the third bed.") }]);
  await sam.text("Added Beds.txt. Nothing was sent.").waitFor();
  await sam.ask("Where do tomatoes grow?");
  await sam.text("Hello from the stand-in.").waitFor();
  const [{ id: chat }] = (await sam.api("GET", "/chats")).body;
  assert.equal((await sam.api("PATCH", "/chats/" + chat, { folder: "Kitchen" })).status, 200);
  assert.equal((await sam.api("POST", "/messages", { project, provider, model, text: "Which tomatoes need shade?" })).status, 200);

  const tablet = await home.device("Sam"), refused = [];
  tablet.page.on("response", (response) => { if (response.status() === 403) refused.push(response.url()); });
  await add(tablet, await link(sam), "Tablet");
  await tablet.newChatPage.waitFor();
  await tablet.message.waitFor();
  for (const name of ["Projects", "Templates", "Rename or remove the folder Kitchen"]) assert.equal(await tablet.button(name).isVisible(), false, name);
  await tablet.page.getByText("Kitchen (1)").waitFor();
  assert.equal(await tablet.button("Which tomatoes need shade?").count(), 0);

  // A search says that there is more on the Mac.
  await tablet.page.getByLabel("Search chats").fill("tomatoes");
  await tablet.text("1 more chat in projects. Open it on the Mac where Home runs.").waitFor();
  assert.equal(await tablet.page.getByRole("button", { name: /^Which tomatoes/ }).count(), 0);
  await tablet.page.getByRole("button", { name: /^Where do tomatoes grow\?/ }).click();
  await tablet.text("Hello from the stand-in.").waitFor();
  // A chat's own file can be read and taken out there, but only the Mac adds one.
  await tablet.button("Ask files (1)").click();
  assert.equal(await tablet.page.getByLabel("Add files to this chat only").count(), 0);
  await tablet.button("Beds.txt").click();
  await tablet.page.getByRole("dialog").getByText("The tomatoes grow in the third bed.").waitFor();
  await tablet.page.keyboard.press("Escape");
  await tablet.button("Take out Beds.txt").click();
  await tablet.button("Ask files").click();
  await tablet.send("And the beans?");
  await eventually("the answer is there", async () => await tablet.page.getByText("Hello from the stand-in.").count() === 2);
  assert.ok(home.provider.requests.at(-1).includes("And the beans?") && !home.provider.requests.at(-1).includes("third bed"));

  // Every page opens, also after a look at what changed, and none of them asks for something it can't have.
  for (const [name, on, off] of [["Files and facts", "Yours", "Choose facts that go with every question"], ["Digests", "Your digests", "Scheduled questions"], ["Usage and activity", "Prices", "Make a health report"], ["People", "Sam (you)"], ["Your account", "Your devices"]]) {
    await tablet.goTo(name);
    await tablet.heading(on).waitFor();
    if (off) assert.equal(await tablet.page.getByText(off).count(), 0, off);
    await look(tablet);
  }
  await tablet.goTo("New chat");
  await tablet.ask("Still fine here?");
  await tablet.text("Hello from the stand-in.").waitFor();
  assert.deepEqual(refused, []);
  // The Mac offers all of it as before.
  await look(sam);
  await sam.goTo("New chat");
  for (const name of ["Projects", "Templates", "Rename or remove the folder Kitchen"]) await sam.button(name).waitFor();
  await sam.button("Ask files").click();
  await sam.page.getByLabel("Add files to this chat only").waitFor();
  await sam.goTo("Usage and activity");
  await sam.button("Make a health report").waitFor();
}, { tasks: true });

setting("A child’s account opens without any devices", async (home) => {
  const sam = await home.furnish(), child = await home.person("Robin");
  await home.setAccess(sam, true);
  const { body: { link: code } } = await sam.api("POST", "/admin/people", { name: "Robin", role: "child" });
  await child.join(`${home.server.origin}/#join=${code}`);
  await child.goTo("Your account");
  await child.button("Sign out other browsers").waitFor();
  assert.equal(await child.page.getByRole("main").getByText(/device/i).count(), 0);
}, { children: true });

workflow("Where Home lets no other devices in, nothing about them is shown", async (home) => {
  const sam = await home.furnish();
  await sam.goTo("Your account");
  await sam.button("Sign out other browsers").waitFor();
  assert.equal(await sam.page.getByRole("main").getByText(/device/i).count(), 0);
  await sam.goTo("People");
  await sam.button("Create invitation").waitFor();
  assert.equal(await sam.page.getByRole("main").getByText(/people’s devices/i).count(), 0);
});

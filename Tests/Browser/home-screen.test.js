// Home on a phone's home screen: what a phone needs to put it there, and what is left when it's opened again. A test
// browser has no home screen, so the last step is for a real phone.
const { ENGINE, assert, eventually } = require("./helper");
const { add, everything, link, look, phone, setting } = require("./network");

/// The app is closed and opened again. Only what the browser saved is still there.
async function openAgain(person, address) {
  const old = person.page;
  person.page = await old.context().newPage();
  person.page.setDefaultTimeout(10_000);
  await old.close();
  return person.page.goto(address).then(() => true, () => false);
}

/// Safari on an iPhone has this value. It is true for an app opened from the home screen.
const iPhone = (person, standalone) => person.page.addInitScript((value) => Object.defineProperty(navigator, "standalone", { value }), standalone);

setting("A phone finds the app's name and icons, and keeps no page", async (home, network) => {
  const sam = await home.furnish();
  await home.setAccess(sam, true);
  const device = await home.device("Sam", phone), stored = [];
  device.page.on("response", (response) => { if (response.headers()["cache-control"] !== "no-store") stored.push(response.url()); });
  await add(device, await link(sam), "Phone");
  await device.newChatPage.waitFor();

  const manifest = await device.page.evaluate(async () => (await fetch(document.querySelector("link[rel=manifest]").href)).json());
  assert.deepEqual([manifest.name, manifest.start_url, manifest.scope, manifest.display], ["localGPT Home", "/", "/", "standalone"]);
  for (const [src, size] of [...manifest.icons.map((icon) => [icon.src, icon.sizes]), ["/icon-180.png", "180x180"]]) {
    const found = await device.page.evaluate((src) => new Promise((done) => {
      const image = Object.assign(new Image(), { src, onload: () => done(`${image.naturalWidth}x${image.naturalHeight}`), onerror: () => done("refused") });
    }), src);
    assert.equal(found, size, src);
  }
  if (ENGINE === "chromium") {
    const { errors, url } = await (await device.page.context().newCDPSession(device.page)).send("Page.getAppManifest");
    assert.deepEqual([errors, url], [[], network.address + "/manifest.webmanifest"]);
  }

  await device.ask("The surprise party");
  await device.text("Hello from the stand-in.").waitFor();
  await device.message.fill("Unsent surprise");
  assert.deepEqual(stored, [], "the browser is told to store no answer");
  assert.deepEqual(await device.page.evaluate(async () => [await caches.keys(), (await navigator.serviceWorker?.getRegistrations() ?? []).length]), [[], 0]);

  // Opened again without a connection there is nothing to see. With one, the person is still signed in.
  await network.down();
  assert.equal(await openAgain(device, network.address), false);
  // The browser may still be on its way to its own page about that.
  const shown = await eventually("the browser is done", () => device.page.content().catch(() => null));
  assert.ok(!/surprise|Sam|stand-in/i.test(shown));
  await network.up();
  assert.equal(await openAgain(device, network.address), true);
  await device.newChatPage.waitFor();
  await device.button("Menu").click();
  await device.button("The surprise party", device.chatList).waitFor();

  // Signed out, also from the Mac while the app was closed.
  await device.button("Sign out Sam").click();
  await device.signInPage.waitFor();
  await openAgain(device, network.address);
  await device.signInPage.waitFor();
  assert.ok(!/surprise|Sam|stand-in/i.test(await everything(device)));
  await device.signIn(network.address);
  await device.newChatPage.waitFor();
  await sam.button("Sign out other browsers").click();
  await sam.text("Done. Only this browser is signed in.").waitFor();
  // A browser may show a page as it was before.
  await device.page.evaluate(() => { dispatchEvent(new PageTransitionEvent("pageshow", { persisted: true })); });
  await device.signInPage.waitFor();
  assert.ok(!/surprise|Sam|stand-in/i.test(await everything(device)));
});

setting("Home comes back by itself after the connection was lost", async (home, network) => {
  const sam = await home.furnish();
  await home.setAccess(sam, true);
  const device = await home.device("Sam", phone);
  await add(device, await link(sam), "Phone");
  await device.newChatPage.waitFor();

  // A reply goes on at the Mac while the phone is away, and nothing is sent twice.
  await device.ask("[hold] The holiday");
  await device.text("The first part").waitFor();
  await network.down();
  await device.text("The home server isn’t answering. Check that localGPT Home is open on the Mac and that this device is on the home’s private network.").waitFor();
  home.provider.release();
  await device.button("Check for the reply").click();
  await device.heading("Chat unavailable").waitFor();
  await network.up();
  await device.button("Try again").click();
  await device.text("The last part").waitFor();
  assert.equal(home.provider.requests.length, 1);

  // Opened too early: the page has no button of the browser to load it again.
  let tries = 0;
  await device.page.route("**/api/state", (route) => { tries++; return route.abort(); });
  await device.page.goto(network.address);
  await device.heading("Can’t open localGPT Home").waitFor();
  await device.button("Try again").press("Enter");
  await device.text("Still can’t open localGPT Home.").waitFor();
  assert.ok(tries > 1);
  assert.equal(await device.page.evaluate(() => document.activeElement.textContent), "Try again", "the keyboard stays on the button");
  await device.page.unroute("**/api/state");
  // Well before the ten seconds after which the page looks by itself.
  await eventually("the chat is back", async () => {
    await device.page.evaluate(() => { dispatchEvent(new Event("online")); });
    return device.text("The last part").isVisible();
  }, 5000);
});

setting("An app on the home screen is added with a pasted link", async (home, network) => {
  const sam = await home.furnish();
  await home.setAccess(sam, true);
  const safari = await home.device("Sam", phone), app = await home.device("Sam", phone);
  await iPhone(safari, false);
  await iPhone(app, true);
  const tip = (person) => person.page.getByText("Add to Home Screen");
  await safari.page.goto(network.address);
  await safari.heading("Add this device first").waitFor();
  await tip(safari).waitFor();
  const address = await link(sam);
  await safari.page.goto(address);
  await safari.page.getByLabel("Name for this device").waitFor();
  await tip(safari).waitFor();

  await app.page.goto(network.address);
  const field = app.page.getByLabel("Link from the Mac");
  await field.waitFor();
  assert.equal(await tip(app).count(), 0);
  for (const [text, problem] of [["home", "Paste the whole link"], [network.address + "/#join=abc", "Paste the whole link"], ["https://other.test/#device=abc", "This link is for https://other.test"]]) {
    await field.fill(text);
    await field.press("Enter");
    await app.text(problem).waitFor();
  }
  for (const viewport of [{ width: 320, height: 568 }, { width: 844, height: 390 }, phone.viewport]) {
    await app.page.setViewportSize(viewport);
    assert.equal(await app.page.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0, "it fits " + viewport.width);
  }
  await field.fill(` ${address} `);
  await field.press("Enter");
  const name = app.page.getByLabel("Name for this device");
  await name.fill("Home screen");
  await app.page.getByLabel("Your name").fill("Sam");
  await app.page.getByLabel("Password").fill(app.password);
  await app.page.getByLabel("Password").press("Enter");
  await app.newChatPage.waitFor();
  // Safari on the same phone isn't added by that. It didn't keep the link either, so it asks for one again.
  await safari.reload();
  await safari.heading("Add this device first").waitFor();
  await look(sam);
  await sam.page.getByRole("listitem").filter({ hasText: "Home screen" }).waitFor();
  await eventually("only one was added", async () => (await sam.api("GET", "/devices")).body.length === 1);
});

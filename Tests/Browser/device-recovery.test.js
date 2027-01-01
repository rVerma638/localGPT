// What someone holding another device can do when its link was used, is old or wrong, or the device was removed (#146).
// Made-up people, through the stand-in for the private network.
const { assert, eventually } = require("./helper");
const { add, everything, link, look, phone, setting } = require("./network");

const narrow = { viewport: { width: 320, height: 640 } };
const row = (person, name) => person.page.getByRole("listitem").filter({ hasText: name });
const wide = (page) => page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
const code = (address) => address.split("#device=")[1];
/// Runs `check` in the page, and counts only a document that was replaced meanwhile as "not yet". Anything else still fails.
const inPage = (page, check) => page.evaluate(check).catch((error) => {
  if (/Execution context was destroyed|navigation|Frame was detached/i.test(error.message)) return false;
  throw error;
});

setting("A used link says how to get a new one, keeps no link, and a pasted new one works", async (home, network) => {
  const sam = await home.furnish();
  await home.setAccess(sam, true);
  const used = await link(sam);
  const first = await home.device("Sam", phone);
  await add(first, used, "Phone");
  await first.newChatPage.waitFor();

  // The same link on another device.
  const second = await home.device("Sam");
  await second.page.goto(used);
  await second.page.getByLabel("Name for this device").waitFor();
  assert.equal(await second.page.evaluate(() => location.hash), "", "the code leaves the address as soon as it is read");
  await second.page.getByLabel("Name for this device").fill("Tablet");
  await second.page.getByLabel("Your name").fill("Sam");
  await second.page.getByLabel("Password", { exact: true }).fill(second.password);
  await second.button("Add device").click();
  await second.text("The code, name or password isn’t right, or the code has expired.").waitFor();
  await second.text("Was the link used already, or is it old?").waitFor();
  await second.text("Choose Make a link for a new device.").waitFor();
  assert.equal(await second.page.getByLabel("Name for this device").inputValue(), "Tablet", "the form stays filled in");

  // Nothing of the link is kept, so a reload asks for one.
  assert.ok(!(await everything(second)).includes(code(used)), "the code is nowhere on the page or in storage");

  // By keyboard to the paste form, with a new link.
  await second.button("Paste a new link").press("Enter");
  await second.heading("Add this device first").waitFor();
  const fresh = await link(sam);
  const field = second.page.getByLabel("Link from the Mac");
  await field.fill(fresh);
  await field.press("Enter");
  await second.page.getByLabel("Name for this device").waitFor();
  assert.equal(await second.page.evaluate(() => location.hash), "");
  await second.page.getByLabel("Name for this device").fill("Tablet");
  await second.page.getByLabel("Your name").fill("Sam");
  await second.page.getByLabel("Password", { exact: true }).fill(second.password);
  await second.page.getByLabel("Password", { exact: true }).press("Enter");
  await second.newChatPage.waitFor();
  await look(sam);
  await sam.goTo("Your account");
  await row(sam, "Tablet").waitFor();
});

setting("A made-up or old code gets the same help, and a reload doesn't bring the link back", async (home, network) => {
  const sam = await home.furnish();
  await home.setAccess(sam, true);
  const device = await home.device("Sam", narrow);
  const madeUp = `${network.address}/#device=${"A".repeat(43)}`;
  await device.page.goto(madeUp);
  await device.page.getByLabel("Name for this device").fill("Old phone");
  await device.page.getByLabel("Your name").fill("Sam");
  await device.page.getByLabel("Password", { exact: true }).fill(device.password);
  await device.page.getByLabel("Password", { exact: true }).press("Enter");
  await device.text("Was the link used already, or is it old?").waitFor();
  await device.button("Paste a new link").scrollIntoViewIfNeeded();
  assert.equal(await wide(device.page), 0, "it fits a 320-pixel screen");
  assert.ok((await device.button("Paste a new link").boundingBox()).height >= 40);

  // A good link, then a reload before using it: the link is gone and has to be pasted.
  // The page is still the failed form, so it waits for the new link's own form, which starts empty and has taken the
  // code out of the address. A reload before then would only open the link again.
  // Only the part after # changes, so the page loads itself again for the link. The test waits for that new document.
  const fresh = await link(sam), loaded = device.page.waitForEvent("load");
  await device.page.goto(fresh);
  await loaded;
  await eventually("the new link's form is open", () => inPage(device.page, () =>
    location.hash === "" && document.querySelector("input[name=device]")?.value === "" && !document.querySelector(".recovery:not([hidden])")));
  await device.reload();
  await device.heading("Add this device first").waitFor();
  await device.text("On the Mac where Home runs, sign in as yourself and open Your account.").waitFor();
  assert.equal(await device.page.evaluate(() => localStorage.length + sessionStorage.length), 0);
});

setting("A removed device keeps nothing private and says how to come back, on a small screen by keyboard", async (home, network) => {
  const sam = await home.furnish(), kim = await home.member(sam);
  await home.setAccess(sam, true);
  const phoneOfKim = await home.device("Kim", narrow);
  await add(phoneOfKim, await link(kim), "Little phone");
  await phoneOfKim.newChatPage.waitFor();
  await phoneOfKim.ask("[hold] The surprise for Sam");
  await phoneOfKim.text("The first part").waitFor();
  await phoneOfKim.message.fill("Unsent secret plan");

  // The owner removes it. Only the owner and admins see other people's devices.
  await sam.goTo("People");
  await sam.pressTwice("Remove", "Remove Little phone?", row(sam, "Little phone"));
  await phoneOfKim.heading("This device was removed").waitFor({ timeout: 15_000 });
  home.provider.release();
  assert.ok(!/surprise|secret|first part|Kim|Sam/i.test(await everything(phoneOfKim)), "nothing of the person is left");
  assert.equal(await phoneOfKim.page.evaluate(() => localStorage.length + sessionStorage.length), 0);
  await phoneOfKim.text("nothing of yours is kept on it").waitFor();
  await phoneOfKim.text("Choose Make a link for a new device.").waitFor();
  assert.equal(await wide(phoneOfKim.page), 0, "it fits a 320-pixel screen");

  // Back in with a new link, by keyboard only.
  const fresh = await link(kim);
  await eventually("the keyboard reaches the link field", async () => {
    await phoneOfKim.page.keyboard.press("Tab");
    return phoneOfKim.page.getByLabel("Link from the Mac").evaluate((node) => node === document.activeElement);
  });
  await phoneOfKim.page.keyboard.type(fresh);
  await phoneOfKim.page.keyboard.press("Enter");
  const name = phoneOfKim.page.getByLabel("Name for this device");
  await eventually("the keyboard is on the first field", () => name.evaluate((node) => node === document.activeElement));
  for (const text of ["Little phone", "Kim", phoneOfKim.password]) {
    await phoneOfKim.page.keyboard.type(text);
    await phoneOfKim.page.keyboard.press(text === phoneOfKim.password ? "Enter" : "Tab");
  }
  await phoneOfKim.newChatPage.waitFor();
  assert.equal(await phoneOfKim.message.inputValue(), "", "the old draft didn't come back");
});

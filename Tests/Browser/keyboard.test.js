const { assert, eventually, sleep, workflow } = require("./helper");

/// What has the keyboard, and whether someone looking at the page can tell.
const look = (page) => page.evaluate(() => {
  const node = document.activeElement;
  if (!node || node === document.body) return null;
  const { left, right, top, width, height } = node.getBoundingClientRect(), style = getComputedStyle(node);
  const hit = document.elementFromPoint(left + width / 2, top + Math.min(height / 2, 20));
  const ring = style.outlineStyle === "none" ? 0 : parseFloat(style.outlineWidth), reach = ring + parseFloat(style.outlineOffset);
  let parent = node.parentElement;
  while (parent && getComputedStyle(parent).overflowX === "visible") parent = parent.parentElement;
  const edge = parent?.getBoundingClientRect();
  node.dataset.stop ??= document.querySelectorAll("[data-stop]").length;
  return {
    stop: node.dataset.stop,
    name: (node.getAttribute("aria-label") || [...node.labels ?? []].map((label) => label.textContent).join(" ") || node.textContent).trim(),
    // The message box shows it on the frame around it.
    marked: ring >= 2 || node.matches(".box textarea"),
    whole: !edge || (left - reach >= edge.left - 1 && right + reach <= edge.right + 1),
    seen: Boolean(hit && (node.contains(hit) || hit.contains(node))),
    inWindow: Boolean(node.closest("dialog")),
    place: `${Math.round(top)} to ${Math.round(top + height)} of ${innerHeight}, under ${hit?.tagName ?? "nothing"}`,
  };
});

/// The same, once the page has scrolled to it. WebKit does that a moment after the control gets the keyboard.
async function lookInView(page) {
  for (let tries = 0; ; tries++) {
    const now = await look(page);
    if (!now || now.seen || tries === 20) return now;
    await sleep(50);
  }
}

/// The key that goes to the next control. Safari goes to every button only with Option held, unless a Mac's settings say otherwise.
async function nextKey(person) {
  for (const key of ["Tab", "Alt+Tab"]) {
    // Two buttons in a row. Safari goes to fields and summaries with either key.
    await person.button("Files and facts").focus();
    await person.page.keyboard.press(key);
    if ((await look(person.page))?.name === "Projects") return key;
  }
  throw new Error("No key goes to the buttons.");
}

/// Goes on with the keyboard until it is on the control with this name.
async function reach(person, key, name) {
  const passed = [];
  for (let presses = 0, last; presses < 90; presses++) {
    const now = await look(person.page);
    if (now && (typeof name === "string" ? now.name === name : name.test(now.name))) return;
    passed.push(now?.name.slice(0, 30));
    // A busy page can stand still for a moment, and would use up all the presses.
    if (now && now.stop === last) await sleep(50);
    last = now?.stop;
    await person.page.keyboard.press(key);
  }
  throw new Error(`The keyboard didn’t get to ${name}. It passed ${passed.join(" | ")}`);
}
/// Waits until a page has opened and has the keyboard. The button that opens it has the same name, and keeps the keyboard until then.
const opened = (person, title) => eventually(`${title} is open`, () => person.page.evaluate((title) =>
  document.activeElement.tagName === "H1" && document.activeElement.textContent === title, title));

const on = (person, name) => eventually(`the keyboard is on ${name}`, async () => {
  const now = await look(person.page);
  return now && (typeof name === "string" ? now.name === name : name.test(now.name));
});

workflow("Signing in and chatting need only the keyboard", async (home) => {
  const owner = await home.furnish();
  const { keyboard } = owner.page;
  await owner.button("Sign out Sam").press("Enter");
  await owner.signInPage.waitFor();
  // The first field has the focus already.
  await keyboard.type("Sam");
  await keyboard.press("Tab");
  await keyboard.type("not my password");
  await keyboard.press("Enter");
  await owner.alert.waitFor();
  await keyboard.press("ControlOrMeta+A");
  await keyboard.type(owner.password);
  await keyboard.press("Enter");
  await owner.newChatPage.waitFor();
  await owner.goTo("People");
  await keyboard.press("Alt+KeyN");
  await owner.newChatPage.waitFor();
  await keyboard.type("Hello");
  await keyboard.press("Shift+Enter");
  await keyboard.type("on two lines");
  assert.equal(home.provider.requests.length, 0);
  await keyboard.press("Enter");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.deepEqual(home.provider.requests, ["Hello\non two lines"]);
});

workflow("Every control can be reached with the keyboard, and shows it", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await home.member(owner);
  await owner.ask("Picnic");
  await owner.text("Hello from the stand-in.").waitFor();
  await owner.api("PATCH", "/chats/" + (await owner.savedChat()).chat.id, { folder: "Trips" });
  await owner.api("POST", "/templates", { name: "Soup", text: "Which soup?" });
  await owner.api("POST", "/facts", { title: "Bins", text: "Tuesday", shared: false });
  await owner.reload();
  await owner.button("Picnic", owner.chatList).waitFor();
  const key = await nextKey(owner);
  await owner.api("POST", "/projects", { name: "Garden" });
  await owner.goTo("Projects");
  // From every page, because one run on a Mac should tell all there is to fix.
  const problems = [];
  for (const width of [1200, 390]) {
    await page.setViewportSize({ width, height: 800 });
    for (const name of ["New chat", "Files and facts", "Projects", "Digests", "Providers and models", "People", "Features", "Usage and activity", "Backup", "Your account"]) {
      await owner.goTo(name);
      if (name === "New chat") {
        // By keyboard, so that something has the focus. Safari gives none to a clicked button, and without a toolbar
        // to go to it would stay at the end of the page, where this button is.
        await owner.button("Add photos, files and more").press("Enter");
        await owner.button("Templates").press("Enter");
        await owner.button("New template").waitFor();
      }
      // Looking for the key left marks too.
      await page.evaluate(() => document.querySelectorAll("[data-stop]").forEach((node) => delete node.dataset.stop));
      const stops = new Set(), wrong = [];
      for (let presses = 0, gaps = 0; presses < 90 && gaps < 4; presses++) {
        await page.keyboard.press(key);
        const now = await lookInView(page);
        if (!now) { gaps++; continue; }
        if (stops.has(now.stop)) break;
        stops.add(now.stop);
        if (!(now.name && now.marked && now.whole && now.seen)) wrong.push(now);
      }
      problems.push(...wrong.map((control) => `${name} at ${width}: can’t tell where the keyboard is: ${JSON.stringify(control)}`));
      const missed = await page.evaluate(() => [...document.querySelectorAll("button, input, select, textarea, summary, a[href]")]
        .filter((node) => !node.disabled && node.checkVisibility({ visibilityProperty: true }) && !node.closest("[inert]") && !node.dataset.stop).map((node) => node.outerHTML.slice(0, 90)));
      problems.push(...missed.map((control) => `${name} at ${width}: passed over: ${control}`));
      // The link that skips the menu covers its button while it has the keyboard.
      await page.evaluate(() => document.activeElement.blur());
    }
  }
  assert.deepEqual(problems, []);
});

workflow("Chats, people and providers are managed without losing the keyboard's place", async (home) => {
  const owner = await home.furnish();
  await home.member(owner);
  const { page } = owner, { keyboard } = page;
  const key = await nextKey(owner);
  const press = async (name) => { await reach(owner, key, name); await keyboard.press("Enter"); };

  await press("New chat");
  await on(owner, "Message");
  await keyboard.type("Picnic");
  await keyboard.press("Enter");
  await owner.text("Hello from the stand-in.").waitFor();
  await press("Chat options");
  await press("Archive");
  await owner.button("Restore to continue").waitFor();
  await on(owner, "Picnic");
  await press("Restore to continue");
  await on(owner, "Message");

  await press("People");
  await opened(owner, "People");
  await press("Make admin");
  await owner.button("Make member").waitFor();
  await on(owner, "Link for a new password");
  await press("Turn off access");
  await keyboard.press("Enter");
  await on(owner, "Turn on access");
  await keyboard.press("Enter");
  await on(owner, "Link for a new password");
  await keyboard.press("Enter");
  await on(owner, /^New password link for Kim/);
  await reach(owner, key, /^Name they’ll sign in with/);
  await keyboard.type("Ana");
  await keyboard.press("Enter");
  await on(owner, /^Invitation for Ana/);

  await press("Providers and models");
  await opened(owner, "Providers and models");
  await press("Replace key");
  await on(owner, "New API key");
  await press("Cancel");
  await on(owner, "Replace key");
  await reach(owner, key, /^Family Small/);
  await keyboard.press("Space");
  await eventually("the model is on", async () => (await owner.api("GET", "/models")).body.length === 2);
  await on(owner, /^Family Small/);
  await press(/^Show \d+ more$/);
  await on(owner, /Embedding/);
  await press("Check connection");
  await owner.text("Connected. The list is up to date.").waitFor();
  await on(owner, "Check connection");
});

workflow("Windows over the page keep the keyboard until they close, and give it back", async (home) => {
  const owner = await home.furnish();
  const { page } = owner, { keyboard } = page;
  await owner.api("POST", "/facts", { title: "Bins", text: "Tuesday", shared: false });
  await owner.ask("Picnic");
  await owner.text("Hello from the stand-in.").waitFor();
  const key = await nextKey(owner);
  /// The browser's own controls come after the last one, and have no place in the page.
  const stays = async (name) => {
    const dialog = page.getByRole("dialog", { name });
    await dialog.waitFor();
    for (const direction of [key, "Shift+" + key]) for (let presses = 0; presses < 9; presses++) {
      await keyboard.press(direction);
      const now = await look(page);
      assert.ok(!now || now.inWindow, `${name}: the keyboard got out, to ${now?.name}`);
    }
    await keyboard.press("Escape");
    await dialog.waitFor({ state: "detached" });
  };
  await reach(owner, key, "Chat options");
  await keyboard.press("Enter");
  await reach(owner, key, "Move to folder");
  await keyboard.press("Enter");
  await stays("Move to a folder");
  await on(owner, "Chat options");
  await reach(owner, key, "Add photos, files and more");
  await keyboard.press("Enter");
  await reach(owner, key, "Templates");
  await keyboard.press("Enter");
  await owner.button("New template").waitFor();
  await reach(owner, key, "New template");
  await keyboard.press("Enter");
  await stays("New template");
  await on(owner, "Templates");
  await reach(owner, key, "Files and facts");
  await keyboard.press("Enter");
  await opened(owner, "Files and facts");
  await reach(owner, key, "Bins");
  await keyboard.press("Enter");
  await stays("Reading a file or fact");
  await on(owner, "Bins");
});

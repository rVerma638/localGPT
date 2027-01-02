const { assert, eventually, workflow } = require("./helper");

const WORDS = "What do seals eat?";
/// A microphone that hums, and a device whose voice only notes what it is given to say. No test uses a real one.
async function furnish(home, { microphone = "hum" } = {}) {
  const owner = await home.furnish();
  await stand(owner, microphone);
  return owner;
}
async function stand(person, microphone = "hum") {
  await person.page.addInitScript((microphone) => {
    window.tracks = [];
    // Made by the press itself, because WebKit keeps a context that is made later silent.
    let context = null;
    addEventListener("click", () => { context ??= new AudioContext(); context.resume(); }, true);
    // On the prototype, because WebKit can make `mediaDevices` anew and then forgets what was put on it.
    MediaDevices.prototype.getUserMedia = async () => {
      if (microphone === "refused") throw new DOMException("no", "NotAllowedError");
      const hum = context.createOscillator(), level = context.createGain(), out = context.createMediaStreamDestination();
      // Someone who speaks for a moment, is quiet, and speaks again later.
      level.gain.value = 0;
      for (let turn = 0; microphone === "hum" && turn < 20; turn++) {
        level.gain.setValueAtTime(0.5, context.currentTime + turn * 3.5 + 0.4);
        level.gain.setValueAtTime(0, context.currentTime + turn * 3.5 + 1.1);
      }
      hum.connect(level).connect(out);
      hum.start();
      window.sound = context;
      window.spoken = context.currentTime + 1.2;
      window.tracks.push(...out.stream.getTracks());
      return out.stream;
    };
    window.said = [];
    const voice = (name, lang, localService, isDefault = false) => ({ name, lang, localService, default: isDefault });
    window.voices = [voice("Maker’s cloud voice", "en-US", false, true), voice("Bad News", "en-US", true), voice("Samantha", "en-US", true), voice("Anna", "de-DE", true)];
    let now = null;
    window.SpeechSynthesisUtterance = class { constructor(text) { this.text = text; } };
    Object.defineProperty(window, "speechSynthesis", { value: {
      getVoices: () => window.voices,
      speak(part) { if (!part.text) return; now = part; window.said.push([part.voice.name, part.text]); if (!window.slow) setTimeout(() => { if (now === part) part.onend(); }, 10); },
      cancel() { const part = now; now = null; part?.onerror?.({ error: "canceled" }); },
    } });
  }, microphone);
  await person.reload();
  await person.message.waitFor();
}
/// Waits until the microphone is on. What the page shows instead goes into the error, because a picture can't be read in a log.
async function listening(person, time) {
  try { await person.text("Listening…").waitFor({ timeout: time }); } catch {
    assert.fail("It never listened: " + JSON.stringify(await person.page.evaluate(() => [document.querySelector(".compose")?.innerText, window.sound?.state, typeof MediaRecorder])));
  }
}
/// By the sound's own clock, which a busy Mac starts late.
const spoken = (person) => person.page.waitForFunction(() => window.sound.currentTime > window.spoken);
/// Opens a new chat from another page, so the one in view is the new one and not one that is about to be replaced.
async function newChat(person) {
  await person.goTo("Your account");
  await person.goTo("New chat");
}
/// Says a sentence. Talk notices by itself when it ends.
async function say(person, way) {
  await person.button(way).click();
  await listening(person);
  await spoken(person);
  if (way === "Dictate") await person.button("Done").click();
}
/// Holds every recording just before it is sent, until `release`.
const hold = (person) => person.page.evaluate(() => {
  const decode = OfflineAudioContext.prototype.decodeAudioData;
  window.decoding = window.decoded = 0;
  OfflineAudioContext.prototype.decodeAudioData = async function (data) {
    window.decoding++;
    await new Promise((go) => { window.letGo = go; });
    try { return await decode.call(this, data); } catch (error) { window.undecoded = String(error); throw error; } finally { window.decoded++; }
  };
});
const held = (person, count) => person.page.waitForFunction((count) => window.decoding === count, count);
async function release(person) {
  await person.page.evaluate(() => window.letGo());
  await person.page.waitForFunction(() => window.decoded === window.decoding);
  await person.page.waitForTimeout(300);
  assert.equal(await person.page.evaluate(() => window.undecoded), undefined);
}
const uploads = (person) => {
  const sent = [];
  person.page.on("request", (request) => { if (request.url().includes("/voice/text")) sent.push(request); });
  return sent;
};
/// The same person on a phone of their own.
async function onPhone(home, { name }, width, height = 640) {
  const phone = await home.person(name, { viewport: { width, height }, hasTouch: true, isMobile: true });
  await phone.signIn();
  await phone.message.waitFor();
  await stand(phone);
  return phone;
}
/// What has the keyboard: the words on a button, or the name of a field.
const place = (person) => person.page.evaluate(() => { const now = document.activeElement; return now.ariaLabel || (now === document.body ? "nothing" : now.textContent); });
/// What a screen reader would read out by itself: each change in a status that was on the page before.
const announced = (person) => person.page.evaluate(() => {
  window.heard = [];
  const known = new WeakSet(document.querySelectorAll("[role=status]"));
  new MutationObserver((changes) => {
    const touched = new Set(changes.map(({ target }) => (target.closest ? target : target.parentElement)?.closest("[role=status]")));
    for (const status of touched) if (status?.checkVisibility() && known.has(status)) window.heard.push(status.textContent.trim());
    for (const status of document.querySelectorAll("[role=status]")) known.add(status);
  }).observe(document.body, { childList: true, subtree: true, characterData: true });
});
/// Puts long words on the buttons, in the way a browser translates a page: an element of its own takes the place of each text.
const LONG = { Dictate: "Nachricht diktieren", Done: "Aufnahme fertigstellen", Cancel: "Aufnahme abbrechen", Talk: "Sprachunterhaltung beginnen",
  "I’m done": "Ich bin fertig mit Sprechen", "Stop and speak": "Unterbrechen und weitersprechen", "Speak again": "Noch einmal sprechen",
  End: "Unterhaltungsmodusbeendigungsschaltfläche", "Read aloud": "Antwort laut vorlesen", "Stop reading": "Vorlesen beenden" };
const translate = (person) => person.page.evaluate((long) => {
  const go = () => {
    for (const button of document.querySelectorAll("button")) {
      if (button.firstChild?.nodeType !== Node.TEXT_NODE || !long[button.textContent]) continue;
      const words = document.createElement("font");
      words.textContent = long[button.textContent];
      button.replaceChildren(words);
    }
  };
  go();
  new MutationObserver(go).observe(document.body, { childList: true, subtree: true, characterData: true });
}, LONG);
/// The voice controls in view that are cut off, reach out of the message box, cover each other or are too small for a finger.
const misfits = (person, least) => person.page.evaluate((least) => {
  const box = document.querySelector(".compose .box"), edge = box.getBoundingClientRect(), wrong = [], seen = [];
  for (const node of box.querySelectorAll(".words > *, .talking p, .talking button, .picker button")) {
    if (!node.checkVisibility()) continue;
    const now = node.getBoundingClientRect(), name = node.textContent || node.ariaLabel;
    if (now.left < edge.left || now.right > edge.right || node.scrollWidth > node.clientWidth + 1) wrong.push(name + " is cut off");
    if (node.tagName === "BUTTON" && now.height < least) wrong.push(name + " is low");
    if (node.tagName === "TEXTAREA" && now.width < 98) wrong.push("the message box is narrow");
    if (seen.some((other) => now.left < other.right && other.left < now.right && now.top < other.bottom && other.top < now.bottom)) wrong.push(name + " covers another");
    seen.push(now);
  }
  if (document.documentElement.scrollWidth > innerWidth) wrong.push("the page is too wide");
  return wrong;
}, least);
const free = (person) => person.page.evaluate(() => window.tracks.every((track) => track.readyState === "ended"));

workflow("Speech becomes text to check before it is sent", async (home) => {
  const owner = await furnish(home);
  await owner.message.fill("Hello.");
  await owner.button("Dictate").click();
  await listening(owner);
  assert.equal(await free(owner), false);
  await spoken(owner);
  await owner.picture("voice-listening");
  await owner.button("Done").click();
  await eventually("the words are in the message box", async () => await owner.message.inputValue() === "Hello. " + WORDS);
  assert.equal(await free(owner), true, "the microphone is off again");
  assert.equal(home.provider.requests.length, 0, "nothing is sent by itself");
  await owner.message.press("Enter");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.deepEqual(home.provider.requests, ["Hello. " + WORDS]);
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("Cancelling, or leaving the page, turns the microphone off and keeps nothing", async (home) => {
  const owner = await furnish(home), sounds = [];
  owner.page.on("request", (request) => { if (request.url().includes("/voice/text")) sounds.push(request.url()); });
  for (const leave of [() => owner.button("Cancel").click(), () => owner.goTo("Your account")]) {
    await newChat(owner);
    await owner.button("Dictate").click();
    await listening(owner);
    await leave();
    await eventually("the microphone is off", () => free(owner));
  }
  await newChat(owner);
  assert.equal(await owner.message.inputValue(), "");
  assert.equal(await owner.button("Dictate").isEnabled(), true);
  await owner.button("Dictate").click();
  await listening(owner);
  await owner.button("Sign out Sam").click();
  await owner.signInPage.waitFor();
  assert.equal(await free(owner), true);
  assert.deepEqual(sounds, []);
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("Silence and a refused microphone are explained", async (home) => {
  const owner = await furnish(home, { microphone: "silent" });
  await owner.button("Dictate").click();
  await listening(owner);
  await spoken(owner);
  await owner.button("Done").click();
  await owner.text("didn’t hear any words").waitFor();
  const kim = await home.member(owner);
  await stand(kim, "refused");
  await kim.button("Dictate").click();
  await kim.text("may not use the microphone").waitFor();
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("An admin gets speech ready once for everyone", async (home) => {
  const owner = await furnish(home), kim = await home.member(owner);
  await stand(kim);
  await kim.button("Dictate").click();
  await kim.text("Ask an admin").waitFor();
  await newChat(owner);
  await owner.button("Dictate").click();
  await owner.button("Get it ready").waitFor();
  await owner.picture("voice-setup");
  await owner.button("Get it ready").click();
  await owner.text("Ready. Press Dictate").waitFor();
  await kim.button("Dictate").click();
  await listening(kim);
}, { env: { HOME_TEST_SPEECH: "setup:" + WORDS } });

workflow("A child can speak, and the child’s rules still decide", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner);
  await stand(child);
  await child.button("Dictate").click();
  await listening(child);
  await spoken(child);
  await child.button("Done").click();
  await eventually("the words are there", async () => await child.message.inputValue() === "Tell me about [drugs]");
  await child.message.press("Enter");
  await eventually("the question was checked", () => home.provider.checks.length === 1);
}, { children: true, env: { HOME_TEST_SPEECH: "Tell me about [drugs]" } });

workflow("An answer is read aloud by this device’s own voice", async (home) => {
  const owner = await furnish(home);
  await owner.ask("Show it [markdown]");
  await owner.button("Read aloud").click();
  await eventually("all of it was read", async () => (await owner.page.evaluate(() => window.said)).at(-1)?.[1] === "The end.");
  await owner.button("Read aloud").waitFor();
  const said = await owner.page.evaluate(() => window.said);
  assert.deepEqual([...new Set(said.map(([voice]) => voice))], ["Samantha"], "neither a voice from the internet nor a joke voice");
  const words = said.map(([, text]) => text);
  assert.equal(words[0], "Plan for the week");
  assert.ok(words.includes("Mon, Sam, soup"), words.join("|"));
  assert.ok(words.includes("There is code here, which is on the screen."));
  assert.ok(!words.some((text) => /\*\*|```|long long/.test(text)), words.join("|"));

  await owner.page.evaluate(() => { window.slow = true; window.said = []; });
  await owner.button("Read aloud").click();
  await owner.button("Stop reading").click();
  await owner.button("Read aloud").click();
  await owner.goTo("Your account");
  assert.equal((await owner.page.evaluate(() => window.said)).length, 2, "it stops with the page");

  await owner.page.evaluate(() => { window.voices = window.voices.filter((voice) => !voice.localService); });
  await owner.openChat("Show it [markdown]");
  await owner.button("Read aloud").click();
  await owner.button("This device has no voice for your language").waitFor();
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("Someone talks with Home without typing", async (home) => {
  const owner = await furnish(home), asked = () => home.provider.requests.length;
  await owner.button("Talk").click();
  await listening(owner);
  await owner.picture("voice-talk");
  // Nobody presses anything from here on.
  await eventually("the answer was read", async () => (await owner.page.evaluate(() => window.said)).length === 1, 20_000);
  assert.deepEqual(await owner.page.evaluate(() => window.said), [["Samantha", "Hello from the stand-in."]]);
  // From the next answer on. Later, that one could be over already, and the press below would wait for the same button
  // until it says "I’m done".
  await owner.page.evaluate(() => { window.slow = true; });
  await eventually("a second question went out in the same chat", () => asked() === 2, 20_000);
  assert.deepEqual(home.provider.requests, [WORDS, WORDS]);
  assert.equal((await owner.api("GET", "/chats")).body.length, 1);

  await owner.button("Stop and speak").click({ timeout: 20_000 });
  await listening(owner);
  await owner.button("End").click();
  assert.equal(await free(owner), true, "the microphone is off");
  assert.equal(await owner.message.isVisible(), true);
  const before = asked();
  await owner.page.waitForTimeout(4000);
  assert.equal(asked(), before, "it is over");
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("A conversation ends with its page, and says what went wrong", async (home) => {
  const owner = await furnish(home);
  await owner.button("Talk").click();
  await listening(owner);
  await owner.goTo("Your account");
  assert.equal(await free(owner), true);
  await newChat(owner);
  await owner.page.route("**/api/messages", (route) => route.fulfill({ status: 403, json: { error: "This isn’t possible now." } }));
  await owner.button("Talk").click();
  await owner.button("Speak again").waitFor({ timeout: 20_000 });
  assert.deepEqual((await owner.page.evaluate(() => window.said)).map(([, text]) => text), ["This isn’t possible now."]);
  assert.equal(await free(owner), true, "the microphone is off while it waits");
  await owner.page.unroute("**/api/messages");
  await owner.button("Speak again").click();
  await eventually("it goes on", () => home.provider.requests.length === 1, 20_000);
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("A child talks until the parents’ limit, and then it stops", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner, { daily: { messages: 1 } });
  await stand(child);
  await child.button("Talk").click();
  await eventually("the answer was read", async () => (await child.page.evaluate(() => window.said)).length === 1, 25_000);
  await eventually("the microphone is off", () => free(child), 20_000);
  assert.equal(home.provider.requests.length, 1);
  await eventually("the message box is gone", async () => !await child.page.locator(".compose .box").isVisible(), 20_000);
  await eventually("the keyboard has a place", async () => await place(child) !== "nothing");
}, { children: true, env: { HOME_TEST_SPEECH: WORDS } });

for (const width of [320, 390]) {
  workflow(`Talking fits a phone ${width} wide, also with long words on the buttons`, async (home) => {
    const phone = await onPhone(home, await home.furnish(), width), { page } = phone;
    assert.equal(await phone.button("Dictate").isVisible(), false, "a phone’s keyboard has it");
    for (const words of [{}, LONG]) {
      const name = (label) => words[label] ?? label;
      if (words === LONG) await translate(phone);
      await page.evaluate(() => { window.slow = false; });
      await newChat(phone);
      await phone.picture(`voice-phone-${width}-${name("Talk")}`);
      assert.deepEqual(await misfits(phone, 44), []);
      await phone.button(name("Talk")).tap();
      await listening(phone);
      assert.deepEqual(await misfits(phone, 44), []);
      await page.evaluate(() => { window.slow = true; });
      await phone.button(name("Stop and speak")).and(page.locator("[aria-disabled=false]")).waitFor({ timeout: 20_000 });
      await phone.picture(`voice-phone-${width}-${name("End")}`);
      assert.deepEqual(await misfits(phone, 44), []);
      // As low as an open keyboard, or a phone on its side, leaves it.
      await page.setViewportSize({ width, height: 300 });
      for (const label of ["Stop and speak", "End"]) {
        await phone.button(name(label)).scrollIntoViewIfNeeded();
        const { y, height: tall } = await phone.button(name(label)).boundingBox();
        assert.ok(y >= 0 && y + tall < 301, `${name(label)} is at ${y}`);
      }
      await page.setViewportSize({ width, height: 640 });
      await phone.button(name("End")).tap();
      assert.equal(await place(phone), name("Talk"), "the message box would open the phone’s keyboard");
      assert.ok((await phone.button(name("Read aloud")).boundingBox()).height >= 44);
    }
  }, { env: { HOME_TEST_SPEECH: WORDS } });

  workflow(`A computer’s window ${width} wide keeps every way to speak`, async (home) => {
    const owner = await furnish(home);
    await owner.page.setViewportSize({ width, height: 640 });
    for (const words of [{}, LONG]) {
      const name = (label) => words[label] ?? label;
      if (words === LONG) await translate(owner);
      await newChat(owner);
      await owner.picture(`voice-narrow-${width}-${name("Talk")}`);
      assert.deepEqual(await misfits(owner, 40), []);
      await owner.button(name("Dictate")).click();
      await listening(owner);
      await owner.picture(`voice-narrow-${width}-${name("Done")}`);
      assert.deepEqual(await misfits(owner, 40), []);
      await owner.button(name("Cancel")).click();
      assert.equal(await place(owner), name("Dictate"));
    }
  }, { env: { HOME_TEST_SPEECH: WORDS } });
}

workflow("Dictate works by keyboard, and says where it is", async (home) => {
  const owner = await furnish(home), { page } = owner, { keyboard } = page;
  await announced(owner);
  await owner.button("Dictate").focus();
  await keyboard.press("Enter");
  await listening(owner);
  await eventually("the keyboard is on the same button", async () => await place(owner) === "Done");
  assert.equal(await owner.button("Done").getAttribute("title"), "Stop listening and write it down");
  await owner.button("Cancel").focus();
  await keyboard.press("Enter");
  assert.equal(await place(owner), "Dictate");
  assert.equal(await owner.button("Dictate").getAttribute("title"), "Say your message");
  assert.equal(await free(owner), true);

  await keyboard.press("Enter");
  await listening(owner);
  await spoken(owner);
  await page.evaluate(() => { window.heard = []; });
  await keyboard.press("Enter");
  await eventually("the words are in the message box", async () => await owner.message.inputValue() === WORDS);
  assert.equal(await place(owner), "Message");
  await eventually("the end is announced", () => page.evaluate(() => window.heard.at(-1)?.startsWith("Your words are in the message box.")));
  assert.ok((await page.evaluate(() => window.heard)).includes("Writing it down…"));
  assert.equal(home.provider.requests.length, 0, "nothing is sent by itself");
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("A conversation leaves the keyboard on the button someone chose", async (home) => {
  const owner = await furnish(home), { page } = owner, { keyboard } = page;
  const reads = (count) => eventually(`${count} answers were read`, async () => (await page.evaluate(() => window.said)).length >= count, 20_000);
  await announced(owner);
  await owner.button("Talk").focus();
  await keyboard.press("Enter");
  await listening(owner);
  assert.equal(await place(owner), "I’m done");
  await page.evaluate(() => {
    window.places = new Set();
    window.noting = setInterval(() => window.places.add(document.activeElement.textContent), 10);
  });
  // The first question also turns the new chat into a saved one, whose page is drawn anew.
  await reads(1);
  await listening(owner);
  assert.ok(!(await page.evaluate(() => [...window.places])).includes("End"), "it never went to End by itself");
  await owner.button("End").focus();
  await page.evaluate(() => window.places.clear());
  await reads(2);
  await listening(owner);
  assert.deepEqual(await page.evaluate(() => [...window.places]), ["End"]);
  const heard = await page.evaluate(() => window.heard);
  for (const step of ["Listening…", "Writing it down…", "Thinking…", "Answering…"]) assert.ok(heard.includes(step), step + " was announced: " + heard);
  await keyboard.press("Enter");
  assert.equal(await place(owner), "Message");
  assert.equal(await free(owner), true);

  // A new conversation in the same chat. While Home works, the first button does nothing, and says so.
  await hold(owner);
  await owner.button("Talk").focus();
  await keyboard.press("Enter");
  await listening(owner);
  await spoken(owner);
  await keyboard.press("Enter");
  await held(owner, 1);
  assert.equal(await place(owner), "I’m done");
  assert.equal(await owner.button("I’m done").isDisabled(), true);
  await keyboard.press("Enter");
  assert.equal(await owner.text("Writing it down…").isVisible(), true);
  await page.evaluate(() => { window.slow = true; });
  const before = home.provider.requests.length;
  await release(owner);
  await owner.button("Stop and speak").and(page.locator("[aria-disabled=false]")).waitFor({ timeout: 20_000 });
  assert.equal(home.provider.requests.length, before + 1);
  assert.equal(await place(owner), "Stop and speak");
  await keyboard.press("Enter");
  await listening(owner);
  assert.equal(await place(owner), "I’m done");
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("A second press right after the first ends nothing", async (home) => {
  const owner = await furnish(home), { page } = owner, sent = uploads(owner);
  await owner.button("Dictate").dblclick();
  await listening(owner);
  await page.waitForTimeout(300);
  assert.equal(await owner.button("Done").isVisible(), true, "it goes on listening");
  await owner.button("Cancel").click();
  assert.equal(sent.length, 0);

  await page.evaluate(() => { window.slow = true; });
  await owner.button("Talk").click();
  const reading = owner.button("Stop and speak").and(page.locator("[aria-disabled=false]"));
  await reading.waitFor({ timeout: 20_000 });
  await reading.dblclick();
  await listening(owner);
  await page.waitForTimeout(300);
  assert.equal(await owner.text("Listening…").isVisible(), true, "it goes on listening");
  await eventually("the next question goes out", () => home.provider.requests.length === 2, 20_000);
  assert.deepEqual(home.provider.requests, [WORDS, WORDS]);
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("What keeps someone from speaking leaves the keyboard where it was", async (home) => {
  const owner = await furnish(home), kim = await home.member(owner);
  await stand(kim);
  for (const way of ["Dictate", "Talk"]) {
    await newChat(kim);
    await kim.button(way).focus();
    await kim.page.keyboard.press("Enter");
    await kim.alert.filter({ hasText: `Ask an admin to press ${way}` }).waitFor();
    await eventually("the keyboard is on " + way, async () => await place(kim) === way);
  }
  await newChat(owner);
  await owner.button("Talk").focus();
  await owner.page.keyboard.press("Enter");
  await owner.button("Get it ready").waitFor();
  assert.equal(await place(owner), "Get it ready");
  await owner.page.keyboard.press("Enter");
  await owner.text("Ready. Press Talk").waitFor();
  await eventually("the keyboard is on Talk", async () => await place(owner) === "Talk");
}, { env: { HOME_TEST_SPEECH: "setup:" + WORDS } });

workflow("Read aloud stops by keyboard, also on a translated page", async (home) => {
  const owner = await furnish(home), { page } = owner, { keyboard } = page, said = () => page.evaluate(() => window.said.length);
  await owner.ask("Hello.");
  await owner.button("Read aloud").waitFor();
  for (const words of [{}, LONG]) {
    if (words === LONG) await translate(owner);
    const name = (label) => words[label] ?? label;
    await page.evaluate(() => { window.slow = true; window.said = []; });
    await owner.button(name("Read aloud")).focus();
    await keyboard.press("Enter");
    await eventually("it reads", async () => await said() === 1);
    assert.equal(await place(owner), name("Stop reading"));
    await keyboard.press("Enter");
    await owner.button(name("Read aloud")).waitFor();
    assert.equal(await place(owner), name("Read aloud"));
    await page.waitForTimeout(300);
    assert.equal(await said(), 1, "it doesn’t begin again");
  }
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("A recording that is still being prepared isn’t sent once it has ended", async (home) => {
  const owner = await furnish(home), sent = uploads(owner);
  await hold(owner);
  const ways = [
    ["Talk", () => owner.button("End").click()],
    ["Talk", () => owner.goTo("Your account")],
    ["Dictate", () => owner.button("New chat").click()],
    ["Dictate", () => owner.goTo("Your account")],
  ];
  await owner.message.fill("Hello.");
  for (const [index, [way, leave]] of ways.entries()) {
    await newChat(owner);
    await say(owner, way);
    await held(owner, index + 1);
    await leave();
    await release(owner);
    await newChat(owner);
    assert.equal(await owner.message.inputValue(), "Hello.", "the draft stays as it was");
    assert.equal(await free(owner), true);
    assert.equal(sent.length, 0, way);
  }
  assert.equal(home.provider.requests.length, 0);
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("A recording never goes out in another person’s session", async (home) => {
  const owner = await furnish(home), kim = await home.member(owner), sent = uploads(owner), { page } = owner;
  await hold(owner);
  let count = 0;
  for (const way of ["Talk", "Dictate"]) {
    await newChat(owner);
    await say(owner, way);
    await held(owner, ++count);
    await owner.button("Sign out Sam").click();
    await owner.signInPage.waitFor();
    await page.getByLabel("Name", { exact: true }).fill(kim.name);
    await page.getByLabel("Password", { exact: true }).fill(kim.password);
    await owner.button("Sign in").click();
    await owner.button("Sign out " + kim.name).waitFor();
    await owner.message.waitFor();
    await release(owner);
    assert.equal(await owner.message.inputValue(), "");
    await owner.button("Sign out " + kim.name).click();
    await owner.signInPage.waitFor();
    await owner.signIn();
    await owner.message.waitFor();
  }
  // Another tab changes the session, and this one doesn't know yet.
  const other = await kim.page.evaluate(() => localStorage.getItem("session")), own = await page.evaluate(() => localStorage.getItem("session"));
  for (const way of ["Talk", "Dictate"]) {
    await newChat(owner);
    await say(owner, way);
    await held(owner, ++count);
    await page.evaluate((other) => localStorage.setItem("session", other), other);
    await release(owner);
    await page.getByRole("main").getByText("You were signed out before this finished.").waitFor();
    await page.evaluate((own) => localStorage.setItem("session", own), own);
    await newChat(owner);
    assert.equal(await owner.message.inputValue(), "");
  }
  assert.equal(sent.length, 0);
  assert.equal(home.provider.requests.length, 0);
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("End also stops a recording that is on its way", async (home) => {
  const owner = await furnish(home), { page } = owner;
  // A request that the page itself gives up. The home Mac never gets to answer.
  await page.evaluate(() => {
    const real = window.fetch;
    window.fetch = (address, options) => !String(address).includes("/voice/text") ? real(address, options) : new Promise((_, fail) => {
      window.sending = "on its way";
      options.signal?.addEventListener("abort", () => { window.sending = "stopped"; fail(options.signal.reason); });
    });
  });
  for (const [way, leave] of [["Talk", () => owner.button("End").click()], ["Dictate", () => owner.goTo("Your account")]]) {
    await newChat(owner);
    await say(owner, way);
    await page.waitForFunction(() => window.sending === "on its way");
    await leave();
    assert.equal(await page.evaluate(() => window.sending), "stopped", way);
  }
  await newChat(owner);
  assert.equal(await owner.message.inputValue(), "");
  assert.equal(home.provider.requests.length, 0);
}, { env: { HOME_TEST_SPEECH: WORDS } });

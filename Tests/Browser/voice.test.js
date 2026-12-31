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
    navigator.mediaDevices.getUserMedia = async () => {
      if (microphone === "refused") throw new DOMException("no", "NotAllowedError");
      const context = new AudioContext(), hum = context.createOscillator(), level = context.createGain(), out = context.createMediaStreamDestination();
      level.gain.value = microphone === "silent" ? 0 : 0.5;
      hum.connect(level).connect(out);
      hum.start();
      await context.resume();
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
      speak(part) { now = part; window.said.push([part.voice.name, part.text]); if (!window.slow) setTimeout(() => { if (now === part) part.onend(); }, 10); },
      cancel() { const part = now; now = null; part?.onerror?.({ error: "canceled" }); },
    } });
  }, microphone);
  await person.reload();
  await person.message.waitFor();
}
const free = (person) => person.page.evaluate(() => window.tracks.every((track) => track.readyState === "ended"));

workflow("Speech becomes text to check before it is sent", async (home) => {
  const owner = await furnish(home);
  await owner.message.fill("Hello.");
  await owner.button("Speak").click();
  await owner.text("Listening…").waitFor();
  assert.equal(await free(owner), false);
  await owner.page.waitForTimeout(700);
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
    await owner.goTo("New chat");
    await owner.button("Speak").click();
    await owner.text("Listening…").waitFor();
    await leave();
    await eventually("the microphone is off", () => free(owner));
  }
  await owner.goTo("New chat");
  assert.equal(await owner.message.inputValue(), "");
  assert.equal(await owner.button("Speak").isEnabled(), true);
  await owner.button("Speak").click();
  await owner.text("Listening…").waitFor();
  await owner.button("Sign out Sam").click();
  await owner.signInPage.waitFor();
  assert.equal(await free(owner), true);
  assert.deepEqual(sounds, []);
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("Silence and a refused microphone are explained", async (home) => {
  const owner = await furnish(home, { microphone: "silent" });
  await owner.button("Speak").click();
  await owner.text("Listening…").waitFor();
  await owner.page.waitForTimeout(700);
  await owner.button("Done").click();
  await owner.text("didn’t hear any words").waitFor();
  const kim = await home.member(owner);
  await stand(kim, "refused");
  await kim.button("Speak").click();
  await kim.text("may not use the microphone").waitFor();
}, { env: { HOME_TEST_SPEECH: WORDS } });

workflow("An admin gets speech ready once for everyone", async (home) => {
  const owner = await furnish(home), kim = await home.member(owner);
  await stand(kim);
  await kim.button("Speak").click();
  await kim.text("Ask an admin").waitFor();
  await owner.goTo("New chat");
  await owner.button("Speak").click();
  await owner.button("Get it ready").waitFor();
  await owner.picture("voice-setup");
  await owner.button("Get it ready").click();
  await owner.text("Ready. Press Speak").waitFor();
  await kim.button("Speak").click();
  await kim.text("Listening…").waitFor();
}, { env: { HOME_TEST_SPEECH: "setup:" + WORDS } });

workflow("A child can speak, and the child’s rules still decide", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner);
  await stand(child);
  await child.button("Speak").click();
  await child.text("Listening…").waitFor();
  await child.page.waitForTimeout(700);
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

workflow("The voice buttons fit a small phone", async (home) => {
  const owner = await furnish(home);
  await owner.page.setViewportSize({ width: 320, height: 640 });
  await owner.goTo("New chat");
  await owner.button("Speak").click();
  await owner.text("Listening…").waitFor();
  await owner.picture("voice-phone");
  assert.ok(await owner.page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  for (const name of ["Done", "Cancel", "Send"]) {
    const box = await owner.button(name).boundingBox();
    assert.ok(box.x >= 0 && box.x + box.width <= 320, `${name} is cut off`);
  }
}, { env: { HOME_TEST_SPEECH: WORDS } });

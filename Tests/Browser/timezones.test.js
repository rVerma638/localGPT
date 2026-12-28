const { assert, workflow } = require("./helper");

const section = (person, name) => person.page.locator("section", { has: person.page.getByRole("heading", { name, exact: true }) });
const row = (person, part, name) => section(person, part).getByRole("listitem").filter({ hasText: name });
// Browsers put different kinds of spaces into a time, and WebKit on a Mac says "at" between the day and the time.
const plain = (text) => text.replace(/\s+/g, " ").replace(/(\d) at (\d)/g, "$1, $2");
const say = (time, timeZone, named) => plain(new Date(time).toLocaleString("en-US", { weekday: "short", day: "numeric", month: "short", hour: "numeric", minute: "2-digit", timeZone, timeZoneName: named ? "short" : undefined }));
const date = (time, timeZone) => new Date(time).toLocaleDateString("en-US", { timeZone });

workflow("A scheduled run has the same time in every list, whatever zone the browser is in", async (home) => {
  const owner = await home.furnish();
  await owner.ask("Hello");
  await owner.text("Hello from the stand-in.").waitFor();
  const { chat } = await owner.savedChat();
  await owner.addFile("Week.md", "- [ ] renew permit\n");
  const [{ entry: file }] = (await owner.api("GET", "/files")).body.files;

  // The same person in two places. In at least one of the far zones it's another day than in Detroit, whenever this runs.
  const viewers = [];
  for (const timezoneId of ["America/Detroit", "UTC"]) {
    const viewer = await home.person("Sam", { timezoneId, locale: "en-US" });
    await viewer.signIn();
    await viewer.newChatPage.waitFor();
    viewers.push([viewer, timezoneId]);
  }
  const at = Math.round(Date.now() / 1000) + 8, time = at * 1000;
  const far = ["Pacific/Kiritimati", "Pacific/Pago_Pago"].find((zone) => date(time, zone) !== date(time, "America/Detroit"));
  assert.ok(far, "a zone with another date");
  const questions = [["Far away", far], ["Universal", "UTC"], ["Near", "America/Detroit"]], ids = {};
  for (const [name, zone] of [...questions, ["Not approved", far]]) {
    const { status, body } = await owner.api("POST", "/tasks", { name, prompt: "Ask " + name, provider: chat.providerID, model: chat.model, limit: { tokens: 1_000_000 }, when: { frequency: "once", at, zone } });
    assert.equal(status, 200, JSON.stringify(body));
    const { id, scope } = body.tasks.find((task) => task.name === name);
    ids[name] = id;
    if (name === "Not approved") continue;
    assert.equal((await owner.api("POST", `/tasks/${id}/approval`, { scope, days: 1 })).status, 200);
  }
  const { body: { digests: [digest] } } = await owner.api("POST", "/digests", { name: "Open items", files: [file.id] });
  assert.equal((await owner.api("POST", `/digests/${digest.id}/schedules`, { frequency: "once", at, zone: far })).status, 200);

  const has = async (person, part, name, words) => {
    const text = plain(await row(person, part, name).textContent());
    assert.ok(text.includes(words), `${part}: "${words}" in "${text}"`);
  };
  const label = async (person, part, name, button) => plain(await row(person, part, name).getByRole("button", { name: button }).getAttribute("aria-label"));
  for (const [viewer, zone] of viewers) {
    await viewer.goTo("Digests");
    for (const [name, own] of questions) {
      await row(viewer, "Question history", name).getByText("Completed").waitFor({ timeout: 40_000 });
      await row(viewer, "New", name).waitFor({ timeout: 20_000 });
      // Another zone than the browser's is named.
      const due = say(time, own, own !== zone);
      await has(viewer, "Scheduled questions", name, `Once, ${due}`);
      await has(viewer, "Question history", name, `For ${due}`);
      await has(viewer, "New", name, `Question for ${due}.`);
      assert.equal(await label(viewer, "Question history", name, /^Open the chat/), `Open the chat of ${name}, ${due}`);
      assert.equal(await label(viewer, "New", name, /^Open/), `Open ${name}, ${due}`);
    }
    await row(viewer, "Question history", "Not approved").getByText("Skipped", { exact: true }).waitFor();
    assert.equal(await label(viewer, "Question history", "Not approved", /^Try again/), `Try again: Not approved, ${say(time, far, true)}`);
    await row(viewer, "Results", "Open items").waitFor({ timeout: 30_000 });
    await row(viewer, "New", "Open items").waitFor({ timeout: 20_000 });
    const due = say(time, far, true);
    await has(viewer, "Schedules", "Open items", `Once, ${due}`);
    await has(viewer, "Results", "Open items", `Scheduled for ${due}`);
    await has(viewer, "New", "Open items", `Digest for ${due}.`);
  }

  // Without its question, a run has no zone of its own. Then it's the browser's, and that is named.
  const [[detroit]] = viewers;
  await detroit.page.setViewportSize({ width: 320, height: 640 });
  assert.equal(await detroit.page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits a small phone");
  await detroit.picture("timezones-phone");
  assert.equal((await owner.api("DELETE", "/tasks/" + ids["Far away"])).status, 200);
  for (const [viewer, zone] of viewers) {
    await row(viewer, "Scheduled questions", "Far away").waitFor({ state: "detached", timeout: 20_000 });
    const due = say(time, zone, true);
    await has(viewer, "Question history", "Far away", `For ${due}`);
    assert.equal(await label(viewer, "Question history", "Far away", /^Open the chat/), `Open the chat of Far away, ${due}`);
    await has(viewer, "Question history", "Universal", `For ${say(time, "UTC", zone !== "UTC")}`);
  }

  // Trying again says when in the same zone as the rest.
  await detroit.page.getByRole("button", { name: /^Try again: Not approved/ }).click();
  const [again] = (await owner.api("GET", "/tasks")).body.runs;
  assert.ok(again.retryOf);
  await row(detroit, "Question history", "You asked for this again").waitFor();
  await has(detroit, "Question history", "You asked for this again", `You asked for this again, ${say(again.started, far, true)}`);
  await has(detroit, "Question history", "Tried again", `Tried again, ${say(again.started, far, true)}`);
}, { tasks: true });

const { assert, eventually, sleep, workflow } = require("./helper");

async function turnOffWhileReplying(home) {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  await kim.ask("Tell me [hold]");
  await kim.text("The first part").waitFor();
  const session = await kim.session();
  await owner.goTo("People");
  await owner.pressTwice("Turn off access", "Sign out and turn off?", owner.personRow("Kim"));
  await owner.text("Access turned off").waitFor();
  return { owner, kim, session };
}

workflow("Turning access off ends a reply and every session", async (home) => {
  const { owner, kim, session } = await turnOffWhileReplying(home);
  assert.equal((await kim.api("GET", "/chats", undefined, session)).status, 401);
  assert.equal((await kim.api("GET", "/state", undefined, session)).body.account, undefined);
  home.provider.release();
  await sleep(500);
  assert.equal(await kim.text("and the last part.").count(), 0);
  assert.equal(home.provider.requests.length, 1);

  await kim.reload();
  await kim.signInPage.waitFor();
  await kim.signIn();
  await kim.text("access is turned off").waitFor();
  await owner.button("Turn on access", owner.personRow("Kim")).click();
  await owner.button("Turn off access", owner.personRow("Kim")).waitFor();
  await kim.signIn();
  await kim.newChatPage.waitFor();
  assert.equal((await kim.savedChat()).messages.at(-1).state, "stopped");
});

workflow("A page clears itself when access ends", async (home) => {
  const { kim } = await turnOffWhileReplying(home);
  await kim.signInPage.waitFor();
  assert.equal(await kim.page.getByText("Tell me").count(), 0);
});

async function twoBrowsers(home) {
  const owner = await home.furnish();
  const first = await home.member(owner);
  const second = await home.person("Kim");
  await second.signIn();
  await second.newChatPage.waitFor();
  await owner.goTo("People");
  const change = async (label, after) => {
    await owner.button(label, owner.personRow("Kim")).click();
    await owner.button(after, owner.personRow("Kim")).waitFor();
  };
  return { browsers: [first, second], promote: () => change("Make admin", "Make member"), demote: () => change("Make member", "Make admin") };
}

workflow("A new role counts at once in every open browser", async (home) => {
  const { browsers, promote, demote } = await twoBrowsers(home);
  const people = (status) => Promise.all(browsers.map(async (kim) => assert.equal((await kim.api("GET", "/admin/people")).status, status)));
  await people(403);
  await promote();
  await people(200);
  for (const kim of browsers) {
    await kim.goTo("Your account");
    await kim.goTo("People");
    await kim.heading("Sam").waitFor();
  }
  await demote();
  await people(403);
  assert.equal((await browsers[0].api("POST", "/admin/people", { name: "Pat", role: "member" })).status, 403);
  for (const kim of browsers) {
    await kim.goTo("Your account");
    assert.equal(await kim.button("People").isVisible(), false);
  }
});

// Pages look every ten seconds, so a wait of ten could end just before they do.
const LOOKS = 25_000;

workflow("Open pages follow a new role without a reload", async (home) => {
  const { browsers, promote, demote } = await twoBrowsers(home);
  await promote();
  for (const kim of browsers) await kim.button("People").waitFor({ timeout: LOOKS });
  await demote();
  for (const kim of browsers) await eventually("the admin pages are gone", async () => !await kim.button("People").isVisible(), LOOKS);
});

workflow("A new role shows when another page is opened meanwhile", async (home) => {
  const { browsers: [kim], promote, demote } = await twoBrowsers(home);
  let arrive;
  // Holds the answer about the account until the new page is open.
  await kim.page.route("**/api/state", async (route) => {
    const answer = await route.fetch();
    await new Promise((done) => { arrive = done; });
    await route.fulfill({ response: answer });
  });
  for (const [change, shown] of [[promote, true], [demote, false]]) {
    await change();
    arrive = null;
    await kim.page.evaluate(() => dispatchEvent(new Event("focus")));
    await eventually("the page asks", () => arrive);
    await kim.goTo("New chat");
    arrive();
    await eventually("the menu fits the role", async () => await kim.button("People").isVisible() === shown);
  }
});

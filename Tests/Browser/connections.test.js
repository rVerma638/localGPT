// The Connections page (#151), against mocked addresses that follow the contract shared with #150:
//   GET    /api/connections                 {connections:[{id,name,enabled,linked,accountLabel,scopes,online}],canManage}
//   POST   /api/connections/:id/link        explicit consent, links the person who asks
//   DELETE /api/connections/:id/link        disconnects the person who asks
//   PUT    /api/admin/connections/:id       owner only, {enabled}
// Every change answers with the refreshed view, and no request names a person. Made-up accounts only.
const { assert, eventually, workflow } = require("./helper");

/// Stands in for the server's connections: availability shared by the home, and one set of links for each person.
class FakeConnections {
  constructor(definitions) {
    this.definitions = definitions.map((item) => ({ enabled: true, ...item }));
    this.links = new Map();
    this.requests = [];
    this.absent = false;
  }

  /// Answers this person's browser. `owner` can change availability. `label` is the made-up account they connect as.
  async serve(person, { owner = false, label }) {
    const links = new Map();
    this.links.set(person.name, links);
    const view = () => ({
      canManage: owner,
      connections: this.definitions.map(({ id, name, purpose, scopes, enabled }) => {
        // Like the server, turning a connection off for the home keeps each person's link until they remove it.
        const link = links.get(id);
        return { id, name, purpose, scopes, enabled, linked: Boolean(link), accountLabel: link?.label ?? null, online: link?.online ?? true };
      }),
    });
    const answer = (route, status, body) => route.fulfill({ status, contentType: "application/json", body: JSON.stringify(body) });
    await person.page.route(/\/api\/(admin\/)?connections(\/|$)/, async (route) => {
      const request = route.request(), { pathname } = new URL(request.url());
      const body = request.postData() ? JSON.parse(request.postData()) : undefined;
      this.requests.push({ person: person.name, method: request.method(), pathname, body });
      if (this.absent) return answer(route, 404, { error: "Not found." });
      const [, admin, id, link] = pathname.match(/^\/api\/(admin\/)?connections(?:\/([^/]+))?(\/link)?$/) ?? [];
      const found = this.definitions.find((item) => item.id === decodeURIComponent(id ?? ""));
      // The owner's list of added services belongs to #153's server part, which this stand-in doesn't have.
      if (admin && (!id || id === "check")) return answer(route, 404, { error: "Not found." });
      if (request.method() === "GET" && !id) return answer(route, 200, view());
      if (!found) return answer(route, 404, { error: "Not found." });
      if (admin && request.method() === "PUT") {
        if (!owner) return answer(route, 403, { error: "Only the owner can change this." });
        found.enabled = body.enabled === true;
        return answer(route, 200, view());
      }
      if (link && request.method() === "POST") {
        if (!found.enabled || body?.consent !== true) return answer(route, 400, { error: "Connecting needs your consent." });
        links.set(found.id, { label, online: true });
        return answer(route, 200, view());
      }
      if (link && request.method() === "DELETE") { links.delete(found.id); return answer(route, 200, view()); }
      return answer(route, 405, { error: "Not allowed." });
    });
  }

  /// Fails if any request carried something that names a person, in its address or its body.
  noPeopleNamed(...people) {
    for (const { pathname, body } of this.requests) {
      assert.match(pathname, /^\/api\/(admin\/)?connections(\/[^/]+(\/link)?)?$/, pathname);
      if (body) assert.deepEqual(Object.keys(body).filter((key) => !["consent", "scopes", "enabled"].includes(key)), [], JSON.stringify(body));
      for (const person of people) assert.ok(!JSON.stringify({ pathname, body }).includes(person.name), `a request named ${person.name}`);
    }
  }
}

const CALENDAR = { id: "calendar", name: "Calendar", purpose: "Lets Home answer questions about your events.", scopes: ["Read your events", "playlists.read"] };
const NOTES = { id: "notes", name: "Notes <img src=x onerror=alert(1)>", purpose: "A made-up notes service.", scopes: ["Read your notes"], enabled: false };
const card = (person, name) => person.page.locator("section.connection", { has: person.page.getByRole("heading", { level: 2, name, exact: true }) });
const focused = (page) => page.evaluate(() => document.activeElement?.textContent ?? "");
const wide = (page) => page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; });

workflow("Each person connects only their own account, after reading what it asks for", async (home) => {
  const fake = new FakeConnections([CALENDAR, NOTES]);
  const owner = await home.person("Sam"), kim = await home.person("Kim");
  await fake.serve(owner, { owner: true, label: "sam@example.test" });
  await fake.serve(kim, { label: "kim@example.test" });
  await owner.createHome();
  await kim.join(await owner.invite("Kim"));

  await kim.goTo("Connections");
  const calendar = card(kim, "Calendar");
  await calendar.getByText("Not connected", { exact: true }).waitFor();
  await calendar.getByText("Lets Home answer questions about your events.").waitFor();
  await calendar.getByText("Read your events").waitFor();
  await calendar.getByText("See your playlists").waitFor();
  assert.equal(await calendar.getByText("playlists.read").count(), 0, "a permission Home knows is said in words");
  assert.equal(await kim.page.getByRole("heading", { name: "For this home" }).count(), 0, "a member can't change availability");
  await card(kim, NOTES.name).getByText("The owner hasn’t made this available in this home.").waitFor();
  assert.equal(await kim.page.locator("img").count(), 0, "a name from the server stays text");

  // Cancelling sends nothing, and Connect gets the keyboard back.
  await calendar.getByRole("button", { name: "Connect", exact: true }).click();
  await kim.page.getByRole("group", { name: "Connect Calendar" }).waitFor();
  assert.equal(await focused(kim.page), "Allow and connect");
  await kim.button("Cancel").press("Enter");
  assert.equal(await focused(kim.page), "Connect");
  assert.equal(fake.requests.filter(({ method }) => method !== "GET").length, 0, "nothing was changed");

  await calendar.getByRole("button", { name: "Connect", exact: true }).click();
  await kim.button("Allow and connect").click();
  await calendar.getByText("Connected as").waitFor();
  await calendar.getByText("kim@example.test").waitFor();
  const posted = fake.requests.find(({ method }) => method === "POST");
  assert.deepEqual(posted.body, { consent: true, scopes: CALENDAR.scopes });

  // Sam's page knows nothing of Kim's account.
  await owner.goTo("Connections");
  await card(owner, "Calendar").getByText("Not connected", { exact: true }).waitFor();
  assert.ok(!(await owner.page.locator("body").innerText()).includes("kim@example.test"));

  // Disconnecting asks once more.
  await calendar.getByRole("button", { name: "Disconnect" }).click();
  await kim.button("Disconnect your account?").click();
  await calendar.getByText("Not connected", { exact: true }).waitFor();
  assert.ok(!(await kim.page.locator("body").innerText()).includes("kim@example.test"));
  fake.noPeopleNamed(owner, kim);
});

workflow("The owner makes a connection available or not, apart from anyone's own consent", async (home) => {
  const fake = new FakeConnections([CALENDAR, NOTES]);
  const owner = await home.person("Sam"), kim = await home.person("Kim");
  await fake.serve(owner, { owner: true, label: "sam@example.test" });
  await fake.serve(kim, { label: "kim@example.test" });
  await owner.createHome();
  await kim.join(await owner.invite("Kim"));

  await owner.goTo("Connections");
  const notes = card(owner, NOTES.name);
  await notes.getByText("Not available", { exact: true }).waitFor();
  await notes.getByRole("button", { name: "Make available" }).click();
  await notes.getByText("Available. Each person decides for themselves whether to connect.").waitFor();
  assert.equal(fake.links.get("Kim").size + fake.links.get("Sam").size, 0, "making it available connects nobody");

  await kim.goTo("Connections");
  await card(kim, "Calendar").getByRole("button", { name: "Connect", exact: true }).click();
  await kim.button("Allow and connect").click();
  await card(kim, "Calendar").getByText("kim@example.test").waitFor();

  // Off for everyone: Home stops using Kim's account, which only Kim can disconnect, and nothing offers to connect it.
  const calendar = card(owner, "Calendar");
  await calendar.getByRole("button", { name: "Turn off for everyone" }).click();
  await owner.button("Turn off for everyone?").click();
  await calendar.getByText("Not available", { exact: true }).waitFor();
  assert.ok(!(await owner.page.locator("body").innerText()).includes("kim@example.test"), "the owner never sees Kim's account");
  await kim.page.evaluate(() => dispatchEvent(new Event("focus")));
  const kimsCalendar = card(kim, "Calendar");
  await kimsCalendar.getByText("It’s off for this home, so Home doesn’t use your account now.").waitFor();
  assert.equal(await kimsCalendar.getByRole("button", { name: /^(Connect|Reconnect)$/ }).count(), 0);
  await kimsCalendar.getByRole("button", { name: "Disconnect" }).click();
  await kim.button("Disconnect your account?").click();
  await kimsCalendar.getByText("The owner hasn’t made this available in this home.").waitFor();
  assert.ok(!(await kim.page.locator("body").innerText()).includes("kim@example.test"));
  fake.noPeopleNamed(owner, kim);
});

workflow("An account that can't be reached says so and can be reconnected, and a page that can't load offers another try", async (home) => {
  const fake = new FakeConnections([CALENDAR]);
  const owner = await home.person("Sam");
  await fake.serve(owner, { owner: true, label: "sam@example.test" });
  await owner.createHome();
  fake.links.get("Sam").set("calendar", { label: "sam@example.test", online: false });

  await owner.goTo("Connections");
  const calendar = card(owner, "Calendar");
  await calendar.getByText("Can’t be reached", { exact: true }).waitFor();
  await calendar.getByText("Home can’t reach this account right now.", { exact: false }).waitFor();
  await calendar.getByRole("button", { name: "Reconnect" }).click();
  await owner.button("Allow and connect").click();
  await calendar.getByText("Connected", { exact: true }).waitFor();

  // The home can't be reached at all.
  await owner.button("New chat").click();
  await owner.text("No models yet").waitFor();
  await owner.page.route(/\/api\/connections$/, (route) => route.abort());
  await owner.goTo("Connections");
  await owner.button("Try again").waitFor();
  await owner.page.unroute(/\/api\/connections$/);
  await owner.button("Try again").click();
  await card(owner, "Calendar").waitFor();
});

workflow("Without connections on the server the menu doesn't offer them", async (home) => {
  // A server without #150 answers 404, whatever the test server in this build has.
  const asked = new Map();
  const absent = (person) => person.page.route(/\/api\/connections$/, (route) => {
    asked.set(person.name, (asked.get(person.name) ?? 0) + 1);
    return route.fulfill({ status: 404, contentType: "application/json", body: JSON.stringify({ error: "Not found." }) });
  });
  const owner = await home.person("Sam"), kim = await home.person("Kim");
  await absent(owner);
  await absent(kim);
  await owner.createHome();
  await kim.join(await owner.invite("Kim"));
  for (const person of [owner, kim]) {
    await person.page.getByRole("button", { name: "Your account", exact: true }).waitFor();
    await eventually(`${person.name}'s page asked`, () => asked.get(person.name) > 0);
    assert.equal(await person.button("Connections").isVisible(), false, person.name);
  }
});

workflow("The test server's own connection works for two adults, and the owner never sees the other's account", async (home) => {
  const owner = await home.person("Sam");
  await owner.createHome();
  const kim = await home.member(owner);
  for (const person of [owner, kim]) {
    await person.goTo("Connections");
    await card(person, "Example playlists").getByText("See your playlists").waitFor();
  }
  await card(owner, "Example playlists").getByRole("button", { name: "Make available" }).click();
  const connect = card(kim, "Example playlists").getByRole("button", { name: "Connect", exact: true });
  await eventually("Kim's page offers it", async () => {
    if (!await connect.isVisible()) await kim.page.evaluate(() => dispatchEvent(new Event("focus")));
    return connect.isVisible();
  });
  await connect.click();
  await kim.button("Allow and connect").click();
  await card(kim, "Example playlists").getByText(/^Example account /).waitFor();
  assert.ok(!/Example account/.test(await owner.page.locator("body").innerText()), "the owner doesn't see Kim's account");
  await card(kim, "Example playlists").getByRole("button", { name: "Disconnect" }).click();
  await kim.button("Disconnect your account?").click();
  await card(kim, "Example playlists").getByRole("button", { name: "Connect", exact: true }).waitFor();
  assert.ok(!/Example account/.test(await kim.page.locator("body").innerText()), "nothing of the account is left");
});

workflow("A child gets no Connections in the menu", async (home) => {
  const owner = await home.furnish(), child = await home.child(owner);
  await child.button("Sign out Robin").waitFor();
  assert.equal(await child.page.evaluate(() => document.querySelector("#connections")?.hidden ?? true), true);
}, { children: true });

workflow("Losing access or signing out leaves nothing of a person's connections on the page", async (home) => {
  const fake = new FakeConnections([CALENDAR]);
  const owner = await home.person("Sam");
  await fake.serve(owner, { owner: true, label: "sam@example.test" });
  await owner.createHome();
  fake.links.get("Sam").set("calendar", { label: "sam@example.test", online: true });

  await owner.goTo("Connections");
  await owner.text("sam@example.test").waitFor();
  fake.absent = true;
  await owner.page.evaluate(() => dispatchEvent(new Event("focus")));
  await owner.text("No models yet").waitFor();
  assert.equal(await owner.button("Connections").isVisible(), false);
  assert.ok(!(await owner.page.locator("body").innerText()).includes("sam@example.test"));

  fake.absent = false;
  await owner.reload();
  await owner.goTo("Connections");
  await owner.text("sam@example.test").waitFor();
  await owner.button("Sign out Sam").click();
  await owner.signInPage.waitFor();
  assert.ok(!(await owner.page.locator("body").innerText()).includes("sam@example.test"));
});

workflow("Connections work by keyboard on a 320-pixel screen", async (home) => {
  const fake = new FakeConnections([CALENDAR]);
  const owner = await home.person("Sam");
  const kim = await home.person("Kim");
  await fake.serve(owner, { owner: true, label: "sam@example.test" });
  await fake.serve(kim, { label: "a-very-long-made-up-address-for-kim@example.test" });
  await owner.createHome();
  await kim.join(await owner.invite("Kim"));
  // Narrowed after joining, because Sign out is behind the menu at this width.
  await kim.page.setViewportSize({ width: 320, height: 640 });
  // Narrowing the window closes the menu when the browser reports the change, which WebKit can do after the menu was
  // opened, so the menu is opened again until Connections shows.
  await eventually("the menu shows Connections", async () => {
    if (!await kim.button("Connections").isVisible()) await kim.button(/^Menu( \d+ new)?$/).click({ timeout: 2000 }).catch(() => {});
    return kim.button("Connections").isVisible();
  });
  await kim.button("Connections").click();
  await kim.page.getByRole("main").getByRole("heading", { name: "Connections", exact: true }).waitFor();
  const connect = card(kim, "Calendar").getByRole("button", { name: "Connect", exact: true });
  await connect.focus();
  await kim.page.keyboard.press("Enter");
  assert.equal(await focused(kim.page), "Allow and connect");
  await kim.page.keyboard.press("Enter");
  await card(kim, "Calendar").getByText("a-very-long-made-up-address-for-kim@example.test").waitFor();
  await eventually("the page fits", async () => await wide(kim.page) === 0);
  for (const button of await kim.page.getByRole("main").getByRole("button").filter({ visible: true }).all()) {
    const box = await button.boundingBox();
    assert.ok(box.height >= 40, `${await button.textContent()} is ${box.height} pixels high`);
  }
  await kim.picture("connections-320");
  fake.noPeopleNamed(owner, kim);
});

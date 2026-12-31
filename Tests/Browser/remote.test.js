// The owner's page for access from other devices. The network is a made-up name: a request that carries it in its Host
// header reaches Home the way a proxy on this Mac would pass it on. Home listens on 127.0.0.1 all the time.
const http = require("node:http");
const { assert, workflow } = require("./helper");

const first = "https://home.family.ts.net", second = "https://home.private.test:8443";
const focused = (page) => page.evaluate(() => document.activeElement.textContent);
const part = (person) => person.page.locator("section", { has: person.page.getByRole("heading", { name: "Access from other devices", exact: true }) });

/// Asks Home as a device in the network would.
function ask(home, address, method, where, body, headers = {}) {
  return new Promise((done, fail) => {
    const request = http.request({ host: "127.0.0.1", port: home.server.port, method, path: "/api" + where, agent: false,
      headers: { Host: new URL(address).host, Origin: address, "Content-Type": "application/json", ...headers } }, async (response) => {
      let text = "";
      for await (const chunk of response) text += chunk;
      done({ status: response.statusCode, body: text ? JSON.parse(text) : null });
    });
    request.on("error", fail);
    request.end(body && JSON.stringify(body));
  });
}

/// Adds a device, and returns what its page would send from then on.
async function enroll(home, owner, address, device) {
  const { link } = (await owner.api("POST", "/devices/code", {})).body;
  const { status, body } = await ask(home, address, "POST", "/devices", { code: link.split("#device=")[1], name: owner.name, password: owner.password, device });
  assert.equal(status, 200, JSON.stringify(body));
  return { Authorization: "Bearer " + body.session, "X-Home-Device": body.secret };
}

async function openAccess(owner, label) {
  await owner.goTo("Your account");
  await owner.button(label).click();
  await owner.page.getByRole("heading", { level: 1, name: "Access from other devices" }).waitFor();
}

workflow("The owner lets other devices in, and turns them away again, only after reading what that does", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  const settings = async () => { const { on, network, address } = (await owner.api("GET", "/admin/access")).body; return { on, network, address }; };
  const off = { on: false, network: "tailscale", address: "" };
  await owner.goTo("Your account");
  await part(owner).getByText("Off. Only this Mac can open this home.").waitFor();
  await openAccess(owner, "Set up access");
  await owner.heading("Access is off").waitFor();
  assert.ok(await page.getByRole("radio", { name: /^Tailscale/ }).isChecked());
  await owner.text("Don’t turn on Funnel, which is public.").waitFor();

  // By keyboard. A wrong address and a cancelled question change nothing.
  const address = page.getByLabel("Address", { exact: true });
  for (const wrong of ["home.family.ts.net", "http://home.family.ts.net", first + "/chats"]) {
    await address.fill(wrong);
    await address.press("Enter");
    await owner.text("Enter the full address").waitFor();
  }
  await address.fill(" https://Home.Family.ts.net/ ");
  await address.press("Enter");
  await owner.heading("Let other devices in?").waitFor();
  assert.equal(await focused(page), "Let other devices in?");
  await owner.text("a new device needs a link from this Mac").waitFor();
  await page.keyboard.press("Escape");
  assert.equal(await focused(page), "Turn access on…");
  assert.deepEqual(await settings(), off);
  // Choosing something else takes the question back.
  await owner.button("Turn access on…").click();
  await owner.heading("Let other devices in?").waitFor();
  await page.getByRole("radio", { name: /^Another private network/ }).check();
  await owner.heading("Let other devices in?").waitFor({ state: "detached" });
  // The server has the last word, and nothing changes then.
  await owner.button("Turn access on…").click();
  await owner.button("Turn access on").click();
  await owner.text("This is a Tailscale address. Choose Tailscale").waitFor();
  assert.deepEqual(await settings(), off);
  assert.equal((await ask(home, first, "GET", "/state")).status, 403);

  await page.getByRole("radio", { name: /^Tailscale/ }).check();
  await owner.button("Turn access on…").press("Enter");
  await owner.button("Turn access on").press("Enter");
  await owner.heading("Access is on").waitFor();
  assert.equal(await focused(page), "Access is on");
  await owner.text("Home can’t tell whether the network works").waitFor();
  assert.deepEqual(await settings(), { on: true, network: "tailscale", address: first });
  assert.equal((await ask(home, first, "GET", "/state")).body.needsDevice, true);

  // The same address again is no change. It never signs anyone out.
  const phone = await enroll(home, owner, first, "Phone");
  assert.equal((await ask(home, first, "GET", "/chats", undefined, phone)).status, 200);
  await owner.button("Switch…").click();
  await owner.text("Home uses this network and address already.").waitFor();
  assert.equal((await ask(home, first, "GET", "/chats", undefined, phone)).status, 200);

  // On a small phone's width. Another network removes the devices, and the page says so before.
  await page.setViewportSize({ width: 320, height: 640 });
  await page.getByRole("radio", { name: /^Another private network/ }).check();
  await address.fill(second);
  await owner.button("Switch…").click();
  await owner.text("1 device added before is removed and needs a new link.").waitFor();
  await owner.text("Everyone on another device is signed out at once").waitFor();
  assert.equal(await page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits");
  assert.equal((await owner.api("GET", "/devices")).body.length, 1, "nothing ends before the yes");
  await owner.button("Switch now").click();
  await owner.text("Home uses the new address now.").waitFor();
  assert.deepEqual((await owner.api("GET", "/devices")).body, []);
  assert.equal((await ask(home, first, "GET", "/state")).status, 403);
  const tablet = await enroll(home, owner, second, "Tablet");
  assert.equal((await ask(home, second, "GET", "/chats", undefined, tablet)).status, 200);

  // Off again. It asks once more, and the device stays in the list for the next time.
  await openAccess(owner, "Change access");
  await owner.button("Turn access off").click();
  assert.equal((await settings()).on, true);
  await owner.button("Sign out every other device?").click();
  await owner.heading("Access is off").waitFor();
  assert.equal((await ask(home, second, "GET", "/chats", undefined, tablet)).status, 403);
  assert.equal((await owner.api("GET", "/devices")).body.length, 1);
  await owner.button("Turn access on…").click();
  await owner.text("1 device added before can sign in again.").waitFor();
  await owner.button("Cancel").click();
  await page.setViewportSize({ width: 1200, height: 800 });
  await owner.reload();
  await owner.goTo("Usage and activity");
  await owner.text("Sam turned off access from other devices").waitFor();
  await owner.text("Sam let other devices in through Tailscale").waitFor();
}, { devices: true });

workflow("Only the owner sees access from other devices, and a home without it says nothing about it", async (home) => {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  await owner.button("Make admin", owner.personRow("Kim")).click();
  await owner.button("Make member", owner.personRow("Kim")).waitFor();
  await kim.reload();
  await kim.goTo("Your account");
  assert.equal(await kim.page.getByText("Access from other devices").count(), 0);
  assert.equal((await kim.api("GET", "/admin/access")).status, 403);
  assert.equal((await kim.api("PUT", "/admin/access", { on: true, network: "tailscale", address: first })).status, 403);

  // As both real apps start it.
  await home.server.kill();
  home.server.env = {};
  await home.server.start();
  await owner.reload();
  await owner.goTo("Your account");
  await owner.heading("This month").waitFor();
  assert.equal(await owner.page.getByText("Access from other devices").count(), 0);
  assert.equal((await owner.api("PUT", "/admin/access", { on: true, network: "tailscale", address: first })).status, 404);
}, { devices: true });

// Access from other devices, through a stand-in for the private network: an HTTPS proxy on this machine with a
// certificate made for the test. Nothing is installed and no name is looked up. No page exists for it yet, so
// these checks talk to the server the way a page would.
const { FakeProvider, KEY, Server, assert, eventually, sleep } = require("./helper");
const { execFileSync } = require("node:child_process");
const fs = require("node:fs");
const http = require("node:http");
const https = require("node:https");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const test = require("node:test");

const NAME = "home.private.test";
const PASSWORD = "correct horse battery";

/// Ends the encryption and passes the browser's own address on, as Tailscale Serve does. In front of it,
/// a tap keeps every byte that crosses the network.
class Network {
  wire = [];

  async start(port) {
    this.folder = fs.mkdtempSync(path.join(os.tmpdir(), "localgpt-network-"));
    const file = (name) => path.join(this.folder, name);
    execFileSync("openssl", ["req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "1", "-subj", "/CN=" + NAME,
                             "-addext", "subjectAltName=DNS:" + NAME, "-keyout", file("key"), "-out", file("cert")], { stdio: "ignore" });
    this.cert = fs.readFileSync(file("cert"));
    this.proxy = https.createServer({ key: fs.readFileSync(file("key")), cert: this.cert }, (request, response) => {
      const headers = { ...request.headers, "x-forwarded-for": "100.64.0.9", "tailscale-user-login": "sam@example.test" };
      // A connection of its own each time: the headers ask Home to close it, so it can't be used again.
      const onward = http.request({ agent: false, host: "127.0.0.1", port, method: request.method, path: request.url, headers }, (answer) => {
        response.writeHead(answer.statusCode, answer.headers);
        answer.pipe(response);
      });
      onward.on("error", () => response.destroy());
      response.on("close", () => onward.destroy());
      request.pipe(onward);
    });
    await new Promise((done) => this.proxy.listen(0, "127.0.0.1", done));
    this.tap = net.createServer((outer) => {
      const inner = net.connect(this.proxy.address().port, "127.0.0.1");
      for (const [from, to] of [[outer, inner], [inner, outer]]) {
        from.on("data", (data) => this.wire.push(data));
        from.on("error", () => to.destroy());
        from.pipe(to);
      }
    });
    await new Promise((done) => this.tap.listen(0, "127.0.0.1", done));
    this.port = this.tap.address().port;
    this.address = `https://${NAME}:${this.port}`;
  }

  stop() {
    this.tap?.close();
    this.proxy?.closeAllConnections();
    this.proxy?.close();
    if (this.folder) fs.rmSync(this.folder, { recursive: true, force: true });
  }
}

/// One browser. `network` is left out for the Mac's own.
class Caller {
  constructor(server, network) { Object.assign(this, { server, network }); }

  open(method, where, body, more = {}) {
    const origin = this.network ? this.network.address : this.server.origin;
    const headers = { Origin: origin, "Content-Type": "application/json", ...more };
    if (this.session) headers.Authorization = "Bearer " + this.session;
    if (this.secret) headers["X-Home-Device"] = this.secret;
    const url = new URL(origin + where);
    const remote = this.network && { ca: this.network.cert, servername: NAME, lookup: (_, options, done) => options.all ? done(null, [{ address: "127.0.0.1", family: 4 }]) : done(null, "127.0.0.1", 4) };
    return new Promise((done, fail) => {
      const request = (this.network ? https : http).request(url, { method, headers, agent: false, ...remote }, done);
      request.on("error", fail);
      request.end(body === undefined ? undefined : JSON.stringify(body));
    });
  }

  async call(method, where, body, expected = 200, more) {
    const response = await this.open(method, where, body, more);
    let text = "";
    for await (const part of response) text += part;
    assert.equal(response.statusCode, expected, `${method} ${where}: ${text}`);
    const answer = text && response.headers["content-type"]?.startsWith("application/json") ? JSON.parse(text) : null;
    if (expected === 200 && answer?.session) this.session = answer.session;
    return answer;
  }

  /// The text of a reply as it arrives.
  async follow(chat) {
    const response = await this.open("GET", `/api/chats/${chat}/reply`);
    const stream = { text: "", ended: false };
    response.on("data", (data) => { stream.text += data; });
    for (const event of ["end", "close", "error"]) response.on(event, () => { stream.ended = true; });
    return stream;
  }

  async enroll(link, device) {
    const answer = await this.call("POST", "/api/devices", { code: link.split("#device=")[1], name: "Sam", password: PASSWORD, device });
    this.secret = answer.secret;
    return this;
  }
}

function setting(name, body) {
  test(name, { timeout: 120_000 }, async () => {
    const provider = new FakeProvider(), server = new Server(), network = new Network();
    server.env = { HOME_TEST_OTHER_DEVICES: "1" };
    try {
      await provider.start();
      await server.start();
      await network.start(server.port);
      const mac = new Caller(server);
      await mac.call("POST", "/api/setup", { code: server.entrance.split("#setup=")[1], name: "Sam", password: PASSWORD });
      const made = await mac.call("POST", "/api/admin/providers", { name: "Stand-in", kind: "compatible", address: provider.address, key: KEY });
      await mac.call("PUT", `/api/admin/providers/${made.id}/models`, { model: "family-small", enabled: true });
      const home = { provider, server, network, mac, model: { provider: made.id, model: "family-small" } };
      home.turnOn = () => mac.call("PUT", "/api/admin/access", { on: true, network: "other", address: network.address });
      home.link = async () => (await mac.call("POST", "/api/devices/code", {})).link;
      home.device = async (label) => new Caller(server, network).enroll(await home.link(), label);
      await body(home);
    } finally {
      await server.stop();
      await provider.stop();
      network.stop();
    }
  });
}

/// Whether anything answers on this port at an address other devices could use.
async function answersElsewhere(port) {
  const addresses = Object.values(os.networkInterfaces()).flat().filter((found) => !found.internal && !found.address.startsWith("fe80"));
  const tries = addresses.map(({ address }) => new Promise((done) => {
    const socket = net.connect({ host: address, port, timeout: 1000 });
    socket.on("connect", () => { socket.destroy(); done(address); });
    for (const event of ["error", "timeout"]) socket.on(event, () => { socket.destroy(); done(null); });
  }));
  return (await Promise.all(tries)).filter(Boolean);
}

setting("Home listens on this Mac only, and the proxy is refused until access is on", async ({ server, network, mac, turnOn, device }) => {
  assert.deepEqual(await answersElsewhere(server.port), []);
  await new Caller(server, network).call("GET", "/", undefined, 403);
  await turnOn();
  assert.deepEqual(await answersElsewhere(server.port), []);
  const phone = await device("Phone");
  await phone.call("GET", "/api/chats");
  await mac.call("PUT", "/api/admin/access", { on: false });
  await phone.call("GET", "/api/chats", undefined, 403);
  await mac.call("GET", "/api/chats");
});

setting("Nothing readable crosses the network or reaches a log", async ({ provider, server, network, mac, model, turnOn, link }) => {
  await turnOn();
  const phone = new Caller(server, network), code = await link();
  await phone.enroll(code, "Wombat phone");
  const chat = await phone.call("POST", "/api/messages", { ...model, text: "The wombat question" });
  await eventually("the reply is saved", async () => (await phone.call("GET", "/api/chats/" + chat.id)).messages.at(-1).text === "Hello from the stand-in.");
  const wire = Buffer.concat(network.wire).toString("latin1"), activity = JSON.stringify(await mac.call("GET", "/api/admin/activity"));
  assert.ok(wire.length > 2000, "the traffic was read");
  const secrets = [code.split("#device=")[1], PASSWORD, phone.secret, phone.session, "wombat question", "Hello from the stand-in", KEY];
  for (const secret of secrets) {
    assert.ok(!wire.includes(secret), "readable on the network");
    assert.ok(!server.output.includes(secret), "printed");
    assert.ok(!activity.includes(secret), "in the activity log");
  }
  assert.equal(provider.requests.length, 1);
  // The same port without encryption, and a browser that doesn't know the certificate.
  await assert.rejects(new Promise((done, fail) => http.get({ host: "127.0.0.1", port: network.port, headers: { Host: NAME } }, done).on("error", fail)));
  await assert.rejects(new Promise((done, fail) => https.get({ host: "127.0.0.1", port: network.port, servername: NAME }, done).on("error", fail)));
});

setting("The proxy's name for a person counts for nothing, and a page there can't pass for a local one", async ({ server, network, turnOn }) => {
  await turnOn();
  const stranger = new Caller(server, network);
  assert.deepEqual(await stranger.call("GET", "/api/state"), { needsDevice: true, needsSetup: false });
  await stranger.call("GET", "/api/chats", undefined, 401);
  await stranger.call("POST", "/api/session", { name: "Sam", password: PASSWORD }, 401);
  for (const host of [`${NAME}:1`, `${NAME}.evil.test:${network.port}`, "evil.test"]) await stranger.call("GET", "/api/state", undefined, 403, { Host: host });
  // Only the browser chooses this header, and a browser puts the address it opened there.
  const origin = { Origin: "http://127.0.0.1:" + server.port };
  await stranger.call("POST", "/api/session", { name: "Sam", password: PASSWORD }, 403, origin);
});

setting("Removing a device stops its reply and leaves the other one running", async ({ provider, mac, model, turnOn, device }) => {
  await turnOn();
  const phone = await device("Phone"), tablet = await device("Tablet");
  const ask = async (caller) => (await caller.call("POST", "/api/messages", { ...model, text: "Wait [hold]" })).id;
  const first = await ask(phone), second = await ask(tablet);
  const [lost, kept] = [await phone.follow(first), await tablet.follow(second)];
  await eventually("both replies arrive", () => lost.text.includes("first part") && kept.text.includes("first part"));
  const { device: { id } } = (await mac.call("GET", "/api/devices")).find((found) => found.device.name === "Phone");
  await mac.call("DELETE", "/api/devices/" + id, undefined, 204);
  await eventually("the lost phone's stream ends", () => lost.ended);
  await phone.call("GET", "/api/chats/" + first, undefined, 401);
  assert.equal((await mac.call("GET", "/api/chats/" + first)).messages.at(-1).state, "stopped");
  provider.release();
  await eventually("the other reply finishes", () => kept.ended && kept.text.includes("last part"));
  assert.ok(!lost.text.includes("last part"));
  await tablet.call("GET", "/api/chats");
});

setting("A crash leaves a code used or unused, and sends nothing twice", async ({ provider, server, network, mac, model, turnOn, link, device }) => {
  await turnOn();
  const phone = await device("Phone");
  let expected = 1, used = 0;
  // The password check takes a while, so some of these are cut off before it and some after.
  for (const delay of [0, 60, 120, 180, 240, 300, 400, 600]) {
    const code = await link(), extra = new Caller(server, network);
    const enrolling = extra.enroll(code, "Extra " + delay).then(() => true, () => false);
    await sleep(delay);
    await server.kill();
    const answered = await enrolling;
    await server.start();
    const devices = await mac.call("GET", "/api/devices");
    const added = devices.length - expected;
    assert.ok(added === 0 || added === 1, "never half");
    if (answered) assert.equal(added, 1);
    await new Caller(server, network).call("POST", "/api/devices", { code: code.split("#device=")[1], name: "Sam", password: PASSWORD, device: "Again" }, added ? 403 : 200);
    expected += 1;
    used += added;
  }
  console.log(`cut off after the code was used: ${used} of 8`);
  await phone.call("GET", "/api/chats");
  const { id } = await phone.call("POST", "/api/messages", { ...model, text: "Wait [hold]" });
  await eventually("the provider has the question", () => provider.requests.length === 1);
  await server.kill();
  await server.start();
  const { messages } = await phone.call("GET", "/api/chats/" + id);
  assert.equal(messages.at(-1).state, "failed");
  await sleep(500);
  assert.equal(provider.requests.length, 1);
});

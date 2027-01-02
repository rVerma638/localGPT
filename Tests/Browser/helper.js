// Shared by every workflow. All selectors are in Person, so a change to the page is followed in one place.
const { strict: assert } = require("node:assert");
const { spawn } = require("node:child_process");
const fs = require("node:fs");
const http = require("node:http");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");
const test = require("node:test");
const playwright = require("playwright");

const KEY = "synthetic-key-7Q2-browser";
const PASSWORD = { Sam: "correct horse battery", other: "a family password" };
const ENGINE = process.env.BROWSER || "chromium";
const SERVER = process.env.HOME_TEST_SERVER || path.join(__dirname, "../../.build/debug/HomeTestServer");
const WAIT = 10_000;

const sleep = (time) => new Promise((done) => setTimeout(done, time));

/// Repeats a check until it returns something truthy.
async function eventually(what, check, time = WAIT) {
  const end = Date.now() + time;
  for (;;) {
    const found = await check();
    if (found) return found;
    if (Date.now() > end) assert.fail("Never happened: " + what);
    await sleep(100);
  }
}

/// A stand-in AI provider. Words in brackets in the newest question choose how it answers.
class FakeProvider {
  requests = [];
  /// The photos in each request, also those of earlier questions, as data addresses.
  photos = [];
  /// Children's questions, as Home had them sorted before an answer.
  checks = [];
  /// The names of the tools offered with each request, and the answers of tools that came back.
  offered = [];
  toolAnswers = [];
  #held = [];

  static markdown = [
    "**Plan** for the week", "", "| Day | Cook | " + "A very wide heading ".repeat(8) + "|", "|---|---|---|", "| Mon | Sam | soup |", "",
    "```html", "<script>window.hacked = 1</script>" + " long".repeat(80), "```", "",
    "<img src=x onerror=\"window.hacked = 1\"> <script>window.hacked = 1</script> <iframe src=\"javascript:parent.hacked=1\"></iframe>",
    "[bad](javascript:window.hacked=1) [worse](data:text/html,<script>window.hacked=1</script>) [good](https://example.com/recipe)", "",
    "The end.",
  ].join("\n");

  async start() {
    this.server = http.createServer((request, response) => this.#answer(request, response).catch(() => response.destroy()));
    await new Promise((done) => this.server.listen(0, "127.0.0.1", done));
    this.address = `http://127.0.0.1:${this.server.address().port}/v1`;
  }

  async #answer(request, response) {
    let body = "";
    for await (const part of request) body += part;
    if (request.headers.authorization !== "Bearer " + KEY) {
      response.writeHead(401);
      return response.end(JSON.stringify({ error: "bad key " + request.headers.authorization }));
    }
    if (request.url === "/v1/models") {
      return response.end(JSON.stringify({ data: ["family-large", "family-small", "text-embedding-1"].map((id) => ({ id })) }));
    }
    const { messages, tools = [] } = JSON.parse(body), content = messages.at(-1).content;
    const question = typeof content === "string" ? content : content.find(({ type }) => type === "text").text;
    this.photos.push(messages.flatMap((message) => Array.isArray(message.content) ? message.content : []).filter(({ type }) => type === "image_url").map(({ image_url: { url } }) => url));
    if (question.includes("[blind]")) { response.writeHead(400); return response.end("{}"); }
    const sorts = messages[0].content.startsWith("You sort what a child wrote");
    (sorts ? this.checks : this.requests).push(question);
    const send = (value) => response.write("data: " + JSON.stringify(value) + "\n\n");
    const say = (content) => send({ choices: [{ delta: { content } }] });
    response.writeHead(200, { "Content-Type": "text/event-stream" });
    const end = () => {
      send({ choices: [], usage: { prompt_tokens: 11, completion_tokens: 7 } });
      response.end("data: [DONE]\n\n");
    };
    // "[tool:name {details}]" in the person's question asks once for the tool whose name holds that word. Once a tool has
    // answered, the stand-in repeats the start of that answer.
    if (!sorts) this.offered.push(tools.map((tool) => tool.function?.name));
    const answers = messages.filter(({ role }) => role === "tool"), asking = [...messages].reverse().find(({ role }) => role === "user");
    const wanted = typeof asking?.content === "string" ? asking.content.match(/\[tool:([\w.-]+)(?: (\{.*?\}))?\]/) : null;
    if (wanted && tools.length && !answers.length) {
      const tool = tools.find(({ function: { name } }) => name.includes(wanted[1].replace(/[^A-Za-z0-9]/g, "_"))) ?? tools[0];
      send({ choices: [{ delta: { tool_calls: [{ index: 0, id: "call-1", type: "function", function: { name: tool.function.name, arguments: wanted[2] ?? "{}" } }] } }] });
      send({ choices: [{ delta: {}, finish_reason: "tool_calls" }] });
      return end();
    }
    if (answers.length) {
      this.toolAnswers.push(...answers.map(({ content }) => String(content)));
      say("The tool said: " + String(answers.at(-1).content).slice(0, 120));
      send({ choices: [{ delta: {}, finish_reason: "stop" }] });
      return end();
    }
    if (sorts) {
      // "[drugs]" or "[danger]" in a child's question says what it is about.
      const last = JSON.parse(question).at(-1).text;
      say(JSON.stringify({ topics: ["adult", "drugs", "risky"].filter((topic) => last.includes(`[${topic}]`)),
        worry: ["sad", "bullied", "danger", "self", "home", "home-self"].find((worry) => last.includes(`[${worry}]`)) ?? "none" }));
    } else if (question.includes("[hold]")) {
      say("The first part ");
      await new Promise((done) => this.#held.push(done));
      say("and the last part.");
    } else if (question.includes("[code]")) {
      say("Try this:\n\n```python\nprint('é 🦭')\n");
      await new Promise((done) => this.#held.push(done));
    } else if (question.includes("[cut]")) {
      say("The first part ");
      return setTimeout(() => response.destroy(), 100);
    } else if (question.includes("[markdown]")) {
      for (const part of FakeProvider.markdown.match(/[\s\S]{1,16}/g)) say(part);
    } else if (question.includes("4417")) {
      say("The boiler code is **4417** [S1]. It changed in May [S99].");
    } else say("Hello from the stand-in.");
    send({ choices: [{ delta: {}, finish_reason: "stop" }] });
    send({ choices: [], usage: { prompt_tokens: 11, completion_tokens: 7 } });
    response.end("data: [DONE]\n\n");
  }

  /// Lets every held reply finish.
  release() { this.#held.splice(0).forEach((done) => done()); }

  stop() {
    this.release();
    this.server.closeAllConnections();
    return new Promise((done) => this.server.close(done));
  }
}

/// The home server in a process of its own, with a new folder. `kill` is a crash: nothing gets a chance to finish.
class Server {
  output = "";
  env = {};

  async start() {
    this.folder ??= fs.mkdtempSync(path.join(os.tmpdir(), "localgpt-home-test-"));
    this.port ??= await new Promise((done) => {
      const probe = net.createServer().listen(0, "127.0.0.1", () => { const { port } = probe.address(); probe.close(() => done(port)); });
    });
    this.origin = `http://127.0.0.1:${this.port}`;
    const child = spawn(SERVER, [this.folder, String(this.port), ...this.extras ?? []], { stdio: ["ignore", "pipe", "pipe"], env: { ...process.env, ...this.env } });
    this.child = child;
    this.ended = new Promise((done) => { child.on("exit", done); child.on("error", done); });
    let printed = "";
    const ready = new Promise((done, fail) => {
      const read = (data) => {
        printed += data;
        this.output += data;
        const line = printed.match(/^ready (\S+)\n/m);
        if (line) done(line[1]);
      };
      child.stdout.on("data", read);
      child.stderr.on("data", read);
      child.on("error", fail);
      child.on("exit", (code) => fail(new Error(`The server ended with ${code}: ${printed}`)));
      setTimeout(() => fail(new Error("The server never became ready: " + printed)), 30_000).unref();
    });
    this.entrance = await ready;
  }

  async kill() {
    this.child.kill("SIGKILL");
    await this.ended;
  }

  async stop() {
    if (this.child) await this.kill();
    if (this.folder) fs.rmSync(this.folder, { recursive: true, force: true });
  }
}

/// One person at a browser of their own.
class Person {
  constructor(home, name, page) { Object.assign(this, { home, name, page }); }

  get password() { return PASSWORD[this.name] ?? PASSWORD.other; }

  // What the page is made of.
  button(name, within = this.page) { return within.getByRole("button", { name, exact: typeof name === "string" }); }
  heading(name) { return this.page.getByRole("heading", { name }); }
  text(text) { return this.page.getByText(text).first(); }
  get message() { return this.page.getByLabel("Message", { exact: true }); }
  get alert() { return this.page.locator('[role="alert"]:visible').first(); }
  get chatList() { return this.page.getByLabel("Chats", { exact: true }); }
  get questions() { return this.page.locator(".message.user"); }
  get signInPage() { return this.heading("Sign in"); }
  get newChatPage() { return this.text("What would you like to ask?"); }
  personRow(name) { return this.page.locator("section", { has: this.page.getByRole("heading", { name: new RegExp("^" + name) }) }); }
  fileRow(title) { return this.page.getByRole("listitem").filter({ has: this.button(title) }); }

  // What people do.
  async createHome() {
    await this.page.goto(this.home.server.entrance);
    await this.page.getByLabel("Your name").fill(this.name);
    await this.#newPassword();
    await this.button("Create account").click();
    await this.button("Sign out " + this.name).waitFor();
  }

  async #newPassword() {
    await this.page.getByLabel("Password, at least").fill(this.password);
    await this.page.getByLabel("Password again").fill(this.password);
  }

  /// Fills in a provider that isn't on the list of known ones, and tests its key.
  async tryProvider(key) {
    const kinds = this.page.getByRole("combobox", { name: /^Provider/ });
    const other = await kinds.getByRole("option", { name: /other/i }).textContent();
    await kinds.selectOption({ label: other });
    await this.page.getByLabel("Name", { exact: true }).fill("Stand-in");
    await this.page.getByLabel("Web address").fill(this.home.provider.address);
    const field = this.page.getByLabel("API key", { exact: true });
    await field.fill(key);
    await field.press("Enter");
  }

  async turnOnModel(name = /family[- ]large/i) {
    await this.page.getByRole("checkbox", { name }).check();
    await eventually("the model is on", async () => (await this.api("GET", "/models")).body.length > 0);
  }

  async goTo(page) {
    // On a narrow screen the pages are behind a button.
    const menu = this.button(/^Menu( \d+ new)?$/);
    if (await menu.isVisible()) await menu.click();
    await this.button(page === "Digests" ? /^Digests( \d+ new)?$/ : page).click();
    if (page === "New chat") await this.newChatPage.waitFor(); else await this.page.getByRole("main").getByRole("heading", { name: page, exact: true }).waitFor();
  }

  async send(text) {
    await this.message.fill(text);
    await this.message.press("Enter");
    await this.questions.filter({ hasText: text }).waitFor();
  }

  async ask(text) {
    await this.goTo("New chat");
    await this.send(text);
  }

  /// WebKit calls requests that a reload cuts off page errors. Only those are set aside, and only until the page is back.
  async reload() {
    this.reloading = ENGINE === "webkit";
    try { await this.page.reload(); } finally { this.reloading = false; }
  }

  /// Exports the open chat. Returns the file's name and text.
  async exportChat(kind) {
    await this.page.getByLabel("Chat options").click();
    const [file] = await Promise.all([this.page.waitForEvent("download"), this.button("Export as " + kind).click()]);
    // WebKit on a Mac hands the name over in decomposed form, as the file system there would.
    return { name: file.suggestedFilename().normalize("NFC"), text: fs.readFileSync(await file.path(), "utf8") };
  }

  /// For someone to look at. Does nothing unless SCREENSHOTS names a folder.
  async picture(name, options) {
    if (!process.env.SCREENSHOTS) return;
    // For each picture in WebKit, Playwright adds an empty style to the page, and the page's own rules refuse it.
    this.pictured = ENGINE === "webkit";
    try { await this.page.screenshot({ path: path.join(process.env.SCREENSHOTS, name + ".png"), ...options }); } finally { this.pictured = false; }
  }

  openChat(title) { return this.button(title, this.chatList).click(); }
  stopReply() { return this.button("Stop").click(); }

  /// Opens what + offers in the message box. It stays open.
  async openAdd() {
    const add = this.button("Add photos, files and more");
    if (await add.getAttribute("aria-expanded") === "false") await add.click();
  }
  /// Opens or closes the choice of files that are in Home. `number` is how many go with the question.
  async filesInHome(number) {
    await this.openAdd();
    await this.button("Files in Home" + (number ? ` (${number})` : "")).click();
  }
  get adding() { return this.page.getByLabel("Photos or files", { exact: true }).and(this.page.locator("input")); }

  /// Returns the one-time link.
  async invite(name) {
    await this.goTo("People");
    await this.page.getByLabel("Name they’ll sign in with").fill(name);
    await this.button("Create invitation").click();
    return this.page.getByLabel("Invitation for " + name).inputValue();
  }

  async join(link) {
    await this.page.goto(link);
    await this.#newPassword();
    await this.button("Join").click();
    await this.button("Sign out " + this.name).waitFor();
  }

  async signIn(address = this.home.server.origin) {
    if (!this.page.url().startsWith(address)) await this.page.goto(address);
    await this.page.getByLabel("Name", { exact: true }).fill(this.name);
    await this.page.getByLabel("Password", { exact: true }).fill(this.password);
    await this.button("Sign in").click();
  }

  async addFile(name, text) {
    await this.goTo("Files and facts");
    await this.page.getByLabel("Choose files").setInputFiles({ name, mimeType: "text/plain", buffer: Buffer.from(text) });
    await this.button(name).waitFor();
  }

  /// Presses a button that asks once more before it acts.
  async pressTwice(label, question, within = this.page) {
    await this.button(label, within).click();
    await this.button(question, within).click();
  }

  /// The page looks for news when its window comes to the front. While it is already looking it leaves that out, so
  /// it is told more than once.
  async lookAgain() {
    for (let turn = 0; turn < 4; turn++) {
      await this.page.evaluate(() => { dispatchEvent(new Event("focus")); });
      await sleep(150);
    }
  }

  /// Asks the server directly with this browser's session, as a changed or hostile page could.
  async api(method, where, body, session) {
    session ??= await this.session();
    const response = await fetch(this.home.server.origin + "/api" + where, {
      method, body: body === undefined ? undefined : JSON.stringify(body),
      headers: { Authorization: "Bearer " + session, Origin: this.home.server.origin, "Content-Type": "application/json" },
    });
    const text = await response.text();
    return { status: response.status, body: text ? JSON.parse(text) : null };
  }

  session() { return this.page.evaluate(() => localStorage.getItem("session")); }

  /// The newest chat as the server has it.
  async savedChat() {
    const { body: [newest] } = await this.api("GET", "/chats");
    return newest && (await this.api("GET", "/chats/" + newest.id)).body;
  }
}

/// A home with a stand-in provider, and everything a browser was sent or complained about.
class Home {
  provider = new FakeProvider();
  server = new Server();
  people = [];
  problems = [];
  #bodies = [];

  /// Opens another browser that shares nothing with the others.
  async person(name, options = {}) {
    const context = await this.browser.newContext({ viewport: { width: 1200, height: 850 }, ...options });
    const page = await context.newPage();
    page.setDefaultTimeout(WAIT);
    const person = new Person(this, name, page);
    this.people.push(person);
    const report = (what) => this.problems.push(`${name}: ${what}`);
    page.on("pageerror", (error) => {
      if (person.reloading && /^Fetch API cannot load http.* due to access control checks\.$/.test(String(error))) return;
      report("page error: " + error);
    });
    page.on("dialog", (dialog) => { report("dialog: " + dialog.message()); dialog.dismiss(); });
    // Refused requests are logged by the browser itself, and each workflow checks the ones it expects.
    page.on("console", (line) => {
      if (line.type() !== "error" || /Failed to load resource/.test(line.text())) return;
      if (person.pictured && /^Refused to apply a stylesheet because its hash/.test(line.text())) return;
      report("console: " + line.text());
    });
    page.on("response", (response) => {
      this.#bodies.push(response.body().then((body) => body.toString() + JSON.stringify(response.headers()), () => ""));
    });
    return person;
  }

  /// An owner with one model turned on.
  async furnish() {
    const owner = await this.person("Sam");
    await owner.createHome();
    await owner.tryProvider(KEY);
    await owner.turnOnModel();
    return owner;
  }

  async member(owner, name = "Kim") {
    const person = await this.person(name);
    await person.join(await owner.invite(name));
    return person;
  }

  /// A made-up child whose parent chose the stand-in's large model. `rules` are changes to what children start with.
  async child(owner, rules, name = "Robin") {
    const { body: { link, linkFor: id } } = await owner.api("POST", "/admin/people", { name, role: "child" });
    const child = await this.person(name);
    await child.join(`${this.server.origin}/#join=${link}`);
    const { body: { providers: [provider] } } = await owner.api("GET", `/admin/people/${id}/rules`);
    await owner.api("PUT", `/admin/providers/${provider.id}/children`, { fingerprint: provider.fingerprint });
    const change = async (values) => assert.equal((await owner.api("PATCH", `/admin/people/${id}/rules`, values)).status, 200, JSON.stringify(values));
    // Always open unless a workflow says otherwise, so the time of day doesn't matter.
    await change({ models: [{ provider: provider.id, model: "family-large" }], hours: { days: Array(7).fill({ from: 0, to: 1440 }) }, ...rules });
    await child.lookAgain();
    return Object.assign(child, { id, change });
  }

  async close() {
    for (const { page } of this.people) await page.context().close();
    // A stream that is cut off has no body to read.
    const received = await Promise.race([Promise.all(this.#bodies), sleep(5000).then(() => { throw new Error("Some answers could not be read."); })]);
    if (this.people.length) assert.ok(received.some((body) => body.includes("needsSetup")), "answers were read");
    assert.ok(!received.some((body) => body.includes(KEY)), "the provider's key reached a browser");
    for (const secret of [KEY, ...Object.values(PASSWORD), ...this.provider.requests, ...this.provider.checks]) {
      assert.ok(!this.server.output.includes(secret), "the server printed something private");
    }
    assert.deepEqual(this.problems, []);
  }
}

/// Runs one independent workflow with a home of its own, and checks at the end that no browser saw an error or a key.
/// With `desktop`, the server also has invented localGPT.app data to preview. With `tasks`, scheduled
/// questions are on from the start, and with `children`, child accounts. In the app an admin turns them on.
function workflow(name, body, { desktop, tasks, children, env, ...options } = {}) {
  test(name, { timeout: 120_000, ...options }, async () => {
    const home = new Home();
    home.server.env = { ...children && { HOME_TEST_CHILDREN: "1" }, ...env };
    try {
      await home.provider.start();
      home.server.extras = [desktop && "desktop", tasks && "tasks"].filter(Boolean);
      await home.server.start();
      home.browser = await playwright[ENGINE].launch();
      try {
        await body(home);
      } catch (error) {
        if (process.env.SCREENSHOTS) {
          fs.mkdirSync(process.env.SCREENSHOTS, { recursive: true });
          for (const person of home.people) {
            const file = `${ENGINE} ${name} ${person.name}.png`.replace(/[^\w.]+/g, "-");
            await person.page.screenshot({ path: path.join(process.env.SCREENSHOTS, file) }).catch(() => {});
          }
        }
        throw error;
      }
      await home.close();
    } finally {
      await home.browser?.close();
      await home.server.stop();
      await home.provider.stop();
    }
  });
}

module.exports = { ENGINE, FakeProvider, KEY, SERVER, Server, assert, eventually, sleep, workflow };

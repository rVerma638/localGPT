// Picking a connection for a question, seeing which tools an answer used, and Home's question before a tool that may change
// something (#168), against the server of #167, a made-up MCP server on this Mac and the stand-in provider. No real service.
const http = require("node:http");
const { assert, eventually, workflow } = require("./helper");

/// A made-up MCP server with a tool that only reads and one that may change something.
class MadeUpNotes {
  calls = [];
  async start() {
    this.server = http.createServer((request, response) => {
      let body = "";
      request.on("data", (chunk) => { body += chunk; });
      request.on("end", () => {
        const { id, method, params } = JSON.parse(body || "{}");
        response.writeHead(200, { "Content-Type": "application/json" });
        const reply = (result) => response.end(JSON.stringify({ jsonrpc: "2.0", id, result }));
        if (method === "tools/list") {
          return reply({ tools: [
            { name: "notes.read", description: "Reads made-up notes.", annotations: { readOnlyHint: true }, inputSchema: { type: "object" } },
            { name: "notes.add", description: "Adds a made-up note.", annotations: { readOnlyHint: false }, inputSchema: { type: "object", properties: { text: { type: "string" } } } },
          ] });
        }
        if (method === "tools/call") {
          this.calls.push({ name: params.name, details: params.arguments, authorization: request.headers.authorization ?? null });
          return reply({ content: [{ type: "text", text: params.name === "notes.read" ? "Made-up note: buy oat milk." : "Added." }] });
        }
        reply({});
      });
    });
    await new Promise((done) => this.server.listen(0, "127.0.0.1", done));
    this.address = `http://127.0.0.1:${this.server.address().port}/`;
  }
  stop() { this.server?.close(); }
}

/// An owner with a model, the made-up notes service allowed for chats and turned on, and their own account connected.
async function withNotes(home, notes) {
  const owner = await home.furnish();
  const { body: { tools } } = await owner.api("POST", "/admin/connections/check", { kind: "mcp", address: notes.address });
  const chatTools = tools.map((tool) => tool.chat).filter(Boolean);
  assert.equal(chatTools.length, 2, JSON.stringify(tools));
  const added = await owner.api("POST", "/admin/connections", { name: "Family notes", kind: "mcp", address: notes.address, tools: [], chatTools });
  assert.equal(added.status, 200, JSON.stringify(added.body));
  const [{ definition: { id } }] = added.body.connections;
  assert.equal((await owner.api("PUT", "/admin/connections/" + id, { enabled: true })).status, 200);
  return { owner, id };
}

async function connect(person, id) {
  assert.equal((await person.api("POST", `/connections/${id}/link`, { consent: true })).status, 200);
}

/// The Connections entry in the + menu, not the page of the same name in the menu of pages.
const plusConnections = (person) => person.page.getByRole("main").getByRole("button", { name: "Connections", exact: true });

/// Opens + and Connections, and ticks the one named.
async function pick(person, name) {
  await person.page.getByRole("button", { name: "Add photos, files and more" }).click();
  await plusConnections(person).click();
  await person.page.getByRole("checkbox", { name: new RegExp("^" + name) }).check();
  await person.button(`Don’t use ${name} for this question`).waitFor();
}

const withService = (body) => async (home) => {
  const notes = new MadeUpNotes();
  await notes.start();
  try { await body(home, notes); } finally { notes.stop(); }
};

workflow("A picked connection is used for that question only, and the reply says which tool it used", withService(async (home, notes) => {
  const { owner, id } = await withNotes(home, notes);
  await connect(owner, id);
  await owner.goTo("New chat");

  // Not picked: nothing is offered to the model.
  await owner.send("[tool:notes.read] What is on my list?");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.deepEqual(home.provider.offered.at(-1), [], "no tool without a pick");

  await owner.goTo("New chat");
  await pick(owner, "Family notes");
  const sent = owner.page.waitForRequest((request) => request.url().endsWith("/api/messages") && request.method() === "POST");
  await owner.send("[tool:notes.read] And now?");
  assert.deepEqual(JSON.parse((await sent).postData()).connections, [id]);
  await owner.text("The tool said: Made-up note: buy oat milk.").waitFor();
  assert.equal(notes.calls.length, 1);
  assert.equal(notes.calls[0].name, "notes.read");
  assert.equal(await owner.page.getByRole("button", { name: /^Don’t use Family notes/ }).count(), 0, "the pick went with the question");

  // The next question in the same chat goes without it.
  await owner.send("[tool:notes.read] Once more?");
  await eventually("the second answer", async () => await owner.page.getByText("Hello from the stand-in.").count() >= 1);
  assert.deepEqual(home.provider.offered.at(-1), []);
  assert.equal(notes.calls.length, 1);
}));

workflow("Before a tool that may change something, Home asks with exactly what would be sent, and a no is kept", withService(async (home, notes) => {
  const { owner, id } = await withNotes(home, notes);
  await connect(owner, id);
  await owner.goTo("New chat");
  await pick(owner, "Family notes");
  await owner.send('[tool:notes.add {"text":"Call the plumber <b>now</b>"}] Add a note');
  const asking = owner.page.getByRole("group", { name: "May Home do this?" });
  await asking.waitFor();
  await asking.getByText("Family notes: notes.add").waitFor();
  await asking.getByText("It may change something in Family notes.", { exact: false }).waitFor();
  assert.match(await asking.locator("pre").textContent(), /"text" : "Call the plumber <b>now<\/b>"|"text": "Call the plumber <b>now<\/b>"/);
  assert.equal(await owner.page.locator("main b").count(), 0, "the details stay text");
  assert.equal(await owner.page.evaluate(() => document.activeElement?.textContent), "May Home do this?", "the question has the keyboard");
  assert.equal(notes.calls.length, 0, "nothing is sent before an answer");

  await asking.getByRole("button", { name: "Don’t allow" }).press("Enter");
  await asking.waitFor({ state: "detached" });
  await eventually("the reply is finished", async () => (await owner.savedChat()).messages.at(-1).state !== "pending");
  assert.equal(notes.calls.length, 0, "a no sends nothing");
}));

workflow("Two open tabs show the same question, and an answer in one is enough", withService(async (home, notes) => {
  const { owner, id } = await withNotes(home, notes);
  await connect(owner, id);
  await owner.goTo("New chat");
  await pick(owner, "Family notes");
  await owner.send('[tool:notes.add {"text":"Water the plants"}] Add a note');
  const first = owner.page.getByRole("group", { name: "May Home do this?" });
  await first.waitFor();

  // The same person in a second tab of the same browser.
  const second = await owner.page.context().newPage();
  await second.goto(owner.page.url());
  await second.locator("nav .list button", { hasText: "Add a note" }).first().click();
  const other = second.getByRole("group", { name: "May Home do this?" });
  await other.waitFor();

  await first.getByRole("button", { name: "Allow", exact: true }).click();
  await eventually("the tool was used once", () => notes.calls.length === 1);
  assert.deepEqual(notes.calls[0].details, { text: "Water the plants" });
  await other.waitFor({ state: "detached" });
  await second.close();
}));

workflow("The question fits a 320-pixel screen and works by keyboard", withService(async (home, notes) => {
  const { owner, id } = await withNotes(home, notes);
  await connect(owner, id);
  await owner.goTo("New chat");
  await pick(owner, "Family notes");
  await owner.page.setViewportSize({ width: 320, height: 640 });
  await owner.message.fill(`[tool:notes.add {"text":"${"A long made-up note ".repeat(20)}"}] Add it`);
  await owner.message.press("Enter");
  const asking = owner.page.getByRole("group", { name: "May Home do this?" });
  await asking.waitFor();
  assert.equal(await owner.page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth), 0, "nothing runs off the side");
  for (const name of ["Allow", "Don’t allow"]) assert.ok((await asking.getByRole("button", { name, exact: true }).boundingBox()).height >= 40, name);
  await asking.getByRole("button", { name: "Allow", exact: true }).focus();
  await owner.page.keyboard.press("Enter");
  await eventually("the tool was used", () => notes.calls.length === 1);
}));

workflow("Only one's own connected services can be picked, and a child has no Connections in the +", withService(async (home, notes) => {
  const { owner, id } = await withNotes(home, notes);
  const kim = await home.member(owner);
  await kim.goTo("New chat");
  await kim.page.getByRole("button", { name: "Add photos, files and more" }).click();
  await plusConnections(kim).click();
  await kim.text("Connect one of your accounts in Connections first.").waitFor();
  assert.equal(await kim.page.getByRole("checkbox", { name: /^Family notes/ }).count(), 0, "the owner's connection isn't Kim's");
  // Sent anyway, it is refused.
  const { body: models } = await kim.api("GET", "/models");
  const refused = await kim.api("POST", "/messages", { provider: models[0].providerID, model: models[0].model, text: "Use theirs", connections: [id] });
  assert.notEqual(refused.status, 200);

  const child = await home.child(owner);
  await child.button("Sign out Robin").waitFor();
  const plus = child.page.getByRole("button", { name: "Add photos, files and more" });
  if (await plus.count()) {
    await plus.click();
    assert.equal(await plusConnections(child).count(), 0);
  }
}), { children: true });

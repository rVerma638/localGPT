const { assert, workflow } = require("./helper");

workflow("Two people see nothing of each other", async (home) => {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  for (const [person, topic] of [[owner, "Birthday surprise"], [kim, "Secret garden"]]) {
    await person.addFile(topic + ".txt", `Notes about the ${topic}.`);
    await person.ask(topic);
    await person.text("Hello from the stand-in.").waitFor();
  }
  for (const [person, other, theirs] of [[owner, kim, "Secret garden"], [kim, owner, "Birthday surprise"]]) {
    await person.reload();
    for (const page of ["New chat", "Files and facts", "Projects", "Digests", "Your account"]) {
      await person.goTo(page);
      assert.equal(await person.page.getByText(theirs).count(), 0, `${person.name} sees ${theirs} in ${page}`);
    }
    // The page isn't the only way to ask.
    const chat = (await other.savedChat()).chat.id;
    const file = (await other.api("GET", "/files")).body.files[0].entry.id;
    const { body: [model] } = await person.api("GET", "/models");
    const asking = { provider: model.providerID, model: model.model, text: "What is in it?" };
    for (const [method, path, body] of [
      ["GET", "/chats/" + chat], ["GET", `/chats/${chat}/reply`], ["DELETE", "/chats/" + chat], ["POST", `/chats/${chat}/stop`, {}],
      ["POST", "/messages", { ...asking, chat }], ["GET", "/files/" + file], ["GET", `/files/${file}/original`], ["DELETE", "/files/" + file],
      ["POST", "/messages", { ...asking, files: [file] }], ["POST", "/digests", { name: "Theirs", files: [file] }],
    ]) assert.equal((await person.api(method, path, body)).status, 404, `${person.name}: ${method} ${path}`);
    assert.deepEqual((await person.api("POST", "/files/search", { text: theirs })).body, []);
  }
  for (const path of ["people", "providers", "usage", "activity", "instructions"]) assert.equal((await kim.api("GET", "/admin/" + path)).status, 403, path);
  assert.equal(await kim.button("People").isVisible(), false);
  assert.equal(home.provider.requests.length, 2);
});

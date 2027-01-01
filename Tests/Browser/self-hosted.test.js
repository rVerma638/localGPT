// A model that runs on this Mac: the usual servers are on the list, need no key, and have problems of their own.
const { assert, workflow } = require("./helper");
const http = require("node:http");

workflow("An admin adds a model on this Mac without a key", async (home) => {
  // Stands in for the model's app. A real one could be running at the usual address, so that one is never used here.
  let loading = false, keys = [];
  const app = http.createServer((request, response) => {
    keys.push(request.headers.authorization);
    if (loading) { response.writeHead(503); return response.end('{"error":{"code":503,"message":"Loading model","type":"unavailable_error"}}'); }
    response.end(JSON.stringify({ data: [{ id: "family-small" }] }));
  });
  await new Promise((ready) => app.listen(0, "127.0.0.1", ready));
  const { port } = app.address();
  try {
    const sam = await home.person("Sam"), { page } = sam;
    await sam.createHome();
    const type = page.locator("select[name=type]"), address = page.getByLabel("Web address"), key = page.getByLabel("API key", { exact: true });
    for (const [label, usual] of [["Ollama on this Mac", 11434], ["LM Studio on this Mac", 1234], ["llama.cpp on this Mac", 9931]]) {
      await type.selectOption({ label });
      assert.equal(await address.inputValue(), `http://127.0.0.1:${usual}/v1`);
      assert.equal(await key.isVisible(), false);
    }
    await page.getByText("no key is needed").waitFor();
    await type.selectOption({ label: "OpenAI" });
    assert.equal(await key.isVisible(), true);

    await type.selectOption({ label: "Ollama on this Mac" });
    await address.fill(`http://127.0.0.1:${port}/v1`);
    await sam.button("Connect").click();
    await page.getByRole("checkbox", { name: /family.small/i }).waitFor();
    loading = true;
    await sam.button("Check connection").click();
    await page.locator(".health", { hasText: "Not ready" }).getByText("still be loading").waitFor();
    await new Promise((done) => { app.close(done); app.closeAllConnections(); });
    await sam.button("Check connection").click();
    await page.locator(".health", { hasText: "Not running" }).getByText("its server is on").waitFor();
    assert.deepEqual(new Set(keys.map((sent) => (sent ?? "").replace("Bearer", "").trim())), new Set([""]));
  } finally { app.close(); }
});

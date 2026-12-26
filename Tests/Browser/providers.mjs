// Checks provider setup, model status, the model test and the model picker in a real browser.
// Everything is made up and stays on this computer. Run it against an empty home, never against a real one:
//   node Tests/Browser/providers.mjs "http://127.0.0.1:8470/#setup=…" [folder for screenshots]
// It needs Playwright. Set BROWSER=webkit to use WebKit.
import assert from "node:assert/strict";
import http from "node:http";
import { createRequire } from "node:module";

const browsers = createRequire(import.meta.url)("playwright");
const [entrance, folder] = process.argv.slice(2);
const password = "correct horse battery";
const sent = [];

// Stands in for a provider, so nothing leaves this computer.
let down = false;
const provider = http.createServer((request, response) => {
  let body = "";
  request.on("data", (data) => { body += data; }).on("end", () => {
    if (down) { response.writeHead(503); return response.end("{}"); }
    if (request.url === "/v1/models") return response.end(JSON.stringify({ data: ["maker/family-large-70b-instruct", "maker/family-old", "maker/family-odd", "maker/embed-1"].map((id) => ({ id })) }));
    const { model } = JSON.parse(body);
    sent.push(model);
    if (model.endsWith("old")) { response.writeHead(404); return response.end("{}"); }
    if (model.endsWith("odd")) { response.writeHead(400); return response.end(JSON.stringify({ error: { code: "unsupported_parameter" } })); }
    response.writeHead(200, { "content-type": "text/event-stream" });
    response.end('data: {"choices":[{"delta":{"content":"OK"},"finish_reason":"stop"}]}\n\ndata: {"choices":[],"usage":{"prompt_tokens":1234,"completion_tokens":5}}\n\ndata: [DONE]\n\n');
  });
}).listen(0, "127.0.0.1");
await new Promise((ready) => provider.once("listening", ready));

const browser = await browsers[process.env.BROWSER ?? "chromium"].launch();
const problems = [];
let failed = 0;
async function open(options) {
  const page = await (await browser.newContext(options)).newPage();
  page.setDefaultTimeout(8000);
  page.on("pageerror", (error) => problems.push(String(error)));
  return page;
}
async function check(name, action) {
  try { await action(); console.log("ok    " + name); } catch (error) { failed++; console.log(`FAIL  ${name}\n      ${error.message}`); }
}
const button = (within, name) => within.getByRole("button", { name, exact: true });
const shot = (page, name) => folder && page.screenshot({ path: `${folder}/providers-${name}.png` });
const row = (page, name) => page.locator(".models li").filter({ has: page.getByRole("checkbox", { name }) });
/// Turning on an untested model opens its details, where the test is.
async function turnOnAndTest(page, name) {
  await row(page, name).getByRole("checkbox").check();
  await button(row(page, name), "Send a test").click();
}

const page = await open({ viewport: { width: 1200, height: 900 } });
await page.goto(entrance);
await page.getByLabel("Your name").fill("Sam");
await page.getByLabel("Password, at least").fill(password);
await page.getByLabel("Password again").fill(password);
await button(page, "Create account").click();

await check("A known provider asks only for a key", async () => {
  await page.locator("select[name=type]").selectOption({ label: "NVIDIA" });
  assert.equal(await page.getByLabel("Web address").isVisible(), false);
  assert.equal(await page.getByLabel("API key", { exact: true }).isVisible(), true);
  assert.equal(await page.getByRole("link", { name: "NVIDIA’s website" }).getAttribute("target"), "_blank");
  await shot(page, "add");
});

await check("Connecting says what is known and what isn't", async () => {
  await page.locator("select[name=type]").selectOption({ label: "Another provider" });
  await page.getByLabel("Name", { exact: true }).fill("Made-up provider");
  await page.getByLabel("Web address").fill(`http://127.0.0.1:${provider.address().port}/v1`);
  await page.getByLabel("API key", { exact: true }).fill("made-up-key-123456");
  await button(page, "Connect").click();
  await page.locator(".health", { hasText: "Connected" }).waitFor();
  await page.getByText("not proven yet").waitFor();
  assert.deepEqual(sent, []);
});

await check("Turning on a model offers a test and sends nothing by itself", async () => {
  const item = row(page, "Family Large 70B Instruct");
  await item.getByRole("checkbox").check();
  await item.getByText("may charge a small amount").waitFor();
  assert.equal(await item.locator(".badge").textContent(), "Not tested");
  await item.getByText("maker/family-large-70b-instruct").waitFor();
  await shot(page, "offer");
  assert.deepEqual(sent, []);
});

await check("Each result has its own label", async () => {
  await button(row(page, "Family Large 70B Instruct"), "Send a test").click();
  await page.getByText("It answered. This model works.").waitFor();
  assert.equal(await row(page, "Family Large 70B Instruct").locator(".badge").textContent(), "Working");
  assert.equal(await page.getByText("not proven yet").count(), 0);
  for (const [name, word] of [["Family Old", "Unavailable"], ["Family Odd", "Doesn’t work here"]]) {
    await turnOnAndTest(page, name);
    await row(page, name).locator(".badge", { hasText: word }).waitFor();
  }
  assert.equal(sent.length, 3);
  await shot(page, "results");
  await button(page, "Show 1 more").click();
  assert.equal(await row(page, "Embed 1").locator(".badge").textContent(), "Not for chat");
  assert.equal(await row(page, "Embed 1").getByRole("checkbox").isDisabled(), true);
});

await check("A failed check shows what to do, and a later one clears it", async () => {
  down = true;
  await button(page, "Check connection").click();
  await page.locator(".health", { hasText: "Having problems" }).getByText("Try again later").waitFor();
  await page.locator(".health", { hasText: "Last connected" }).waitFor();
  await shot(page, "trouble");
  down = false;
  await button(page, "Check connection").click();
  await page.locator(".health .badge.good", { hasText: "Connected" }).waitFor();
});

const picked = (within) => within.getByLabel("Model", { exact: true }).evaluate((select) => select.selectedOptions[0].textContent);
await check("The picker starts with a working model and names the others", async () => {
  await button(page, "New chat").click();
  await page.getByText("What would you like").waitFor();
  assert.equal(await picked(page), "Family Large 70B Instruct · Made-up provider");
  const options = await page.getByLabel("Model", { exact: true }).locator("option").allTextContents();
  assert.ok(options.some((text) => text.endsWith("(unavailable last time)")) && options.some((text) => text.endsWith("(doesn’t work here)")), options.join());
});

await check("A reply shows what the provider counted", async () => {
  await page.getByLabel("Message", { exact: true }).fill("A made-up question");
  await page.keyboard.press("Enter");
  await page.getByText("1,234 tokens read · 5 written").waitFor();
  await shot(page, "reply");
});

await check("A choice follows the person to another browser, and a swap is never silent", async () => {
  await button(page, "New chat").click();
  await page.getByText("What would you like").waitFor();
  const saved = page.waitForResponse((response) => response.url().endsWith("/models/preferred"));
  await page.getByLabel("Model", { exact: true }).selectOption({ label: "Family Old · Made-up provider (unavailable last time)" });
  assert.equal((await saved).status(), 204);
  const other = await open({ viewport: { width: 390, height: 800 } });
  await other.goto(new URL("/", entrance).href);
  await other.getByLabel("Name").fill("Sam");
  await other.getByLabel("Password").fill(password);
  await button(other, "Sign in").click();
  await other.getByText("Family Old didn’t work last time, so Family Large 70B Instruct is selected.").waitFor();
  await shot(other, "swapped");
  await button(other, "Menu").click();
  await button(other, "Providers and models").click();
  await row(other, "Family Large 70B Instruct").locator("summary").click();
  assert.equal(await other.evaluate(() => document.documentElement.scrollWidth - innerWidth), 0);
  await shot(other, "phone");
});

await check("A new key clears what was known", async () => {
  await button(page, "Providers and models").click();
  await button(page, "Replace key").first().click();
  await page.getByLabel("New API key").fill("made-up-key-654321");
  await page.locator("form.panel", { has: page.getByLabel("New API key") }).getByRole("button", { name: "Replace key" }).click();
  await page.getByText("key ending 4321").waitFor();
  assert.equal(await row(page, "Family Large 70B Instruct").locator(".badge").textContent(), "Not tested");
  await page.getByText("not proven yet").waitFor();
  assert.equal(await page.getByText("made-up-key").count(), 0);
});

if (problems.length) { failed++; console.log("FAIL  Page errors\n      " + problems.join("\n      ")); }
await browser.close();
provider.close();
process.exit(failed ? 1 : 0);

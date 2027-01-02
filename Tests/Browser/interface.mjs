// Checks Home's shared interface in a real browser: navigation, narrow windows, dark mode, keyboard use and messages.
// Everything is made up and stays on this computer. Run it against an empty home, never against a real one:
//   node Tests/Browser/interface.mjs "http://127.0.0.1:8470/#setup=…" [folder for screenshots]
// It needs Playwright. Set AXE to the path of axe.min.js to include the accessibility rules, and BROWSER=webkit to use WebKit.
import assert from "node:assert/strict";
import http from "node:http";
import { createRequire } from "node:module";

const require = createRequire(import.meta.url);
const browsers = require("playwright");
const [entrance, folder] = process.argv.slice(2);
const home = new URL("/", entrance).href;
const password = "correct horse battery";

// Stands in for a provider, so nothing leaves this computer.
const provider = http.createServer((request, response) => {
  request.resume().on("end", () => {
    if (request.url === "/v1/models") return response.end(JSON.stringify({ data: [{ id: "family-large" }] }));
    response.writeHead(200, { "content-type": "text/event-stream" });
    response.write('data: {"choices":[{"delta":{"content":"A made-up"}}]}\n\n');
    // Long enough for the page to start following the reply.
    setTimeout(() => response.end('data: {"choices":[{"delta":{"content":" reply."}}]}\n\ndata: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n'), 700);
  });
}).listen(0, "127.0.0.1");
await new Promise((ready) => provider.once("listening", ready));

const browser = await browsers[process.env.BROWSER ?? "chromium"].launch();
const problems = [];
let failed = 0;

async function open(options) {
  const context = await browser.newContext(options);
  const page = await context.newPage();
  page.setDefaultTimeout(8000);
  page.on("pageerror", (error) => problems.push(String(error)));
  return page;
}
async function check(name, action) {
  try { await action(); console.log("ok    " + name); } catch (error) { failed++; console.log(`FAIL  ${name}\n      ${error.message}`); }
}
const button = (page, name) => page.getByRole("button", { name, exact: true });
const focused = (page) => page.evaluate(() => document.activeElement.textContent || document.activeElement.tagName);
const shot = (page, name) => folder && page.screenshot({ path: `${folder}/${name}.png` });
const wide = (page) => page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
async function rules(page, where, kinds = ["wcag2a", "wcag2aa", "wcag21aa", "wcag22aa", "best-practice"]) {
  if (!process.env.AXE) return;
  await page.addScriptTag({ path: process.env.AXE }).catch(() => {});
  const found = await page.evaluate(async (runOnly) => (await axe.run({ runOnly })).violations
    .map(({ id, nodes }) => `${id}: ${nodes.map(({ html }) => html.slice(0, 120)).join(" | ")}`), kinds);
  assert.deepEqual(found, [], where);
}

const page = await open({ viewport: { width: 1200, height: 850 }, bypassCSP: true });
await page.goto(entrance);
await page.getByLabel("Your name").fill("Sam");
await page.getByLabel("Password, at least").fill(password);
await page.getByLabel("Password again").fill(password);
await rules(page, "setup");
await button(page, "Create account").click();
await page.locator("select[name=type]").selectOption({ label: "Another provider" });
await page.getByLabel("Name", { exact: true }).fill("Made-up provider");
await page.getByLabel("Web address").fill(`http://127.0.0.1:${provider.address().port}/v1`);
await page.getByLabel("API key", { exact: true }).fill("made-up-key-123456");
await button(page, "Connect").click();
await page.getByRole("checkbox", { name: "Family Large" }).check();
await page.getByText("1 of 1 models on").waitFor();

const pages = ["Files and facts", "Projects", "Digests", "Providers and models", "People", "Usage and activity", "Backup", "Your account"];

await check("Every page marks its menu entry, names itself and takes focus", async () => {
  for (const name of pages) {
    await button(page, name).click();
    await page.getByRole("heading", { level: 1, name }).waitFor();
    assert.deepEqual(await page.locator("nav [aria-current=page]").allTextContents(), [name]);
    assert.equal(await page.title(), name + " · localGPT Home");
    assert.equal(await focused(page), name);
    assert.equal(await page.locator("h1").count(), 1);
  }
  await button(page, "New chat").click();
  await page.getByText("What would you like").waitFor();
  assert.deepEqual(await page.locator("nav [aria-current=page]").allTextContents(), ["New chat"]);
  assert.equal(await page.title(), "localGPT Home");
});

await check("The first Tab stop skips the menu", async () => {
  await page.reload();
  await page.getByText("What would you like").waitFor();
  assert.equal(await page.evaluate(() => document.querySelector("a[href], button, input, select, textarea").textContent), "Skip to the page");
  await button(page, "Skip to the page").focus();
  assert.ok((await button(page, "Skip to the page").boundingBox()).y >= 0);
  await page.keyboard.press("Enter");
  assert.equal(await page.evaluate(() => document.activeElement.ariaLabel), "Message");
});

await check("A finished reply is announced and the chat title stays out of the tab", async () => {
  await page.getByLabel("Message", { exact: true }).fill("A made-up question");
  await page.keyboard.press("Enter");
  await page.getByText("A made-up reply.").waitFor();
  await page.locator(".spoken", { hasText: "The reply is finished." }).waitFor({ state: "attached" });
  assert.equal(await page.title(), "localGPT Home");
  await rules(page, "chat");
});

await check("A saved change is confirmed and the keyboard keeps its place", async () => {
  await button(page, "Files and facts").click();
  const form = page.locator("form", { has: button(page, "Save fact") });
  await form.getByLabel("Name").fill("Bins");
  await form.getByLabel("Fact").fill("The bins go out on Tuesday.");
  await button(page, "Save fact").press("Enter");
  await page.locator(".notice", { hasText: "Fact saved." }).waitFor();
  assert.equal(await focused(page), "Save fact");
});

await check("Something removed elsewhere offers the latest page", async () => {
  const other = await page.context().newPage();
  await other.goto(home);
  await button(other, "Files and facts").click();
  await button(other, "Remove").focus();
  await other.keyboard.press("Enter");
  await other.keyboard.press("Enter");
  await other.locator(".notice", { hasText: "Removed." }).waitFor();
  await other.close();
  await button(page, "Remove").focus();
  await page.keyboard.press("Enter");
  await page.keyboard.press("Enter");
  await button(page, "Show the latest").click();
  await page.getByText("Nothing here yet.").waitFor();
});

await check("A page that can't load says so, offers another try and recovers", async () => {
  await page.route("**/api/admin/people", (route) => route.abort());
  await button(page, "People").click();
  await page.getByRole("alert").filter({ hasText: "isn’t answering" }).waitFor();
  await page.unroute("**/api/admin/people");
  await button(page, "Try again").click();
  await page.getByText("Sam (you)").waitFor();
});

await check("A chat that can't load offers another try and a new chat", async () => {
  await page.route("**/api/chats/*", (route) => route.abort());
  await page.locator("nav .list button").first().click();
  await button(page, "Try again").waitFor();
  assert.equal(await page.locator("main").getByRole("button", { name: "New chat" }).count(), 1);
  await page.unroute("**/api/chats/*");
  await button(page, "Try again").click();
  await page.getByText("A made-up reply.").waitFor();
});

await check("A slow page says it is opening, and never replaces a page opened after it", async () => {
  await page.route("**/api/admin/usage", async (route) => { await new Promise((done) => setTimeout(done, 900)); await route.continue().catch(() => {}); });
  await button(page, "Usage and activity").click();
  await page.getByText("Opening…").waitFor();
  await page.getByRole("heading", { name: "Activity", exact: true }).waitFor();
  await page.waitForTimeout(400);
  assert.equal(await page.getByText("Opening…").count(), 0);
  await button(page, "Usage and activity").click();
  await button(page, "Backup").click();
  await page.waitForTimeout(1300);
  await page.getByRole("heading", { level: 1, name: "Backup" }).waitFor();
  await page.unroute("**/api/admin/usage");
});

const token = await page.evaluate(() => localStorage.getItem("session"));
await Promise.all(["light", "dark"].map(async (colorScheme) => {
  const page = await open({ colorScheme, bypassCSP: true });
  await page.addInitScript((value) => localStorage.setItem("session", value), token);
  await page.goto(home);
  await check(`Every page fits and follows the accessibility rules, ${colorScheme}`, async () => {
    for (const [width, height] of [[1200, 850], [820, 1180], [390, 780], [320, 568]]) {
      await page.setViewportSize({ width, height });
      for (const name of [...pages, "New chat"]) {
        if (width <= 760) await button(page, "Menu").click();
        await button(page, name).click();
        await (name === "New chat" ? page.getByText("What would you like") : page.getByRole("heading", { level: 1, name })).waitFor();
        assert.ok(await wide(page) <= 0, `${name} is ${await wide(page)}px too wide at ${width}`);
        const cut = await page.evaluate(() => [...document.querySelectorAll("main :is(button, input, select, textarea)")].filter((node) => node.offsetWidth && node.getBoundingClientRect().right > innerWidth + 1).map((node) => node.outerHTML.slice(0, 80)));
        assert.deepEqual(cut, [], `${name} at ${width}`);
        if ([1200, 390].includes(width)) await rules(page, `${name} at ${width}`);
        await shot(page, `${colorScheme}-${width}-${name.replaceAll(" ", "-")}`);
      }
    }
    const background = await page.evaluate(() => getComputedStyle(document.body).backgroundColor);
    assert.equal(background, colorScheme === "dark" ? "rgb(23, 23, 28)" : "rgb(255, 255, 255)");
  });
  await page.context().close();
}));

await check("Printing uses the light colors even in dark mode", async () => {
  await page.emulateMedia({ colorScheme: "dark", media: "print" });
  assert.equal(await page.evaluate(() => getComputedStyle(document.body).color), "rgb(29, 27, 38)");
  await page.emulateMedia({ colorScheme: "light", media: "screen" });
});

await check("The phone menu holds focus, closes with Escape or a click outside, and never sticks", async () => {
  await page.setViewportSize({ width: 390, height: 780 });
  const inert = () => page.evaluate(() => document.querySelector("main").inert);
  await button(page, "Menu").click();
  assert.equal(await focused(page), "New chat");
  assert.equal(await inert(), true);
  await rules(page, "open menu", ["wcag2a", "wcag2aa", "wcag21aa", "wcag22aa"]);
  await shot(page, "menu");
  await page.keyboard.press("Escape");
  assert.equal(await focused(page), "Menu");
  assert.equal(await inert(), false);
  // After a click, Safari leaves the focus on the page itself.
  await button(page, "Menu").click();
  await page.evaluate(() => document.activeElement.blur());
  await page.keyboard.press("Escape");
  assert.equal(await inert(), false);
  await button(page, "Menu").click();
  await page.mouse.click(380, 400);
  assert.equal(await inert(), false);
  await button(page, "Menu").click();
  await page.setViewportSize({ width: 1200, height: 850 });
  await page.waitForFunction(() => !document.querySelector("main").inert);
});

await check("Every menu entry can be reached in a low window", async () => {
  await page.setViewportSize({ width: 740, height: 340 });
  await button(page, "Menu").click();
  await button(page, "Sign out Sam").scrollIntoViewIfNeeded();
  const box = await button(page, "Sign out Sam").boundingBox();
  assert.ok(box.y >= 0 && box.y + box.height <= 340, JSON.stringify(box));
  await page.keyboard.press("Escape");
});

await check("A saved chat, its options and search fit a phone and follow the accessibility rules", async () => {
  for (const colorScheme of ["light", "dark"]) {
    await page.emulateMedia({ colorScheme });
    await page.setViewportSize({ width: 390, height: 780 });
    await button(page, "Menu").click();
    await page.getByLabel("Search chats").fill("made-up");
    await page.locator("nav .found button").waitFor();
    await rules(page, "search", ["wcag2a", "wcag2aa", "wcag21aa", "wcag22aa"]);
    await page.locator("nav .found button").click();
    await page.locator("main").getByText("A made-up reply.").waitFor();
    await page.getByLabel("Chat options").click();
    await rules(page, "chat options");
    await shot(page, "options-" + colorScheme);
    await button(page, "Rename").click();
    await page.getByLabel("Chat name").waitFor();
    assert.ok(await wide(page) <= 0);
    await rules(page, "renaming", ["wcag2a", "wcag2aa", "wcag21aa", "wcag22aa"]);
    await shot(page, "rename-" + colorScheme);
    await button(page, "Cancel").click();
    await page.getByLabel("Chat options").waitFor();
    assert.equal(await page.evaluate(() => document.activeElement.ariaLabel), "Chat options");
    await button(page, "Add photos, files and more").click();
    await button(page, "Files in Home").click();
    await page.locator("input[type=file]").setInputFiles({ name: "Lamp.txt", mimeType: "text/plain", buffer: Buffer.from("A made-up lamp.") });
    await button(page, "Take out Lamp.txt").waitFor();
    assert.ok(await wide(page) <= 0);
    await rules(page, "files for a question", ["wcag2a", "wcag2aa", "wcag21aa", "wcag22aa"]);
    await shot(page, "files-" + colorScheme);
    await button(page, "Take out Lamp.txt").click();
    await button(page, "Add photos, files and more").click();
    await button(page, "Menu").click();
    await page.getByLabel("Search chats").fill("");
    await page.keyboard.press("Escape");
  }
  await page.emulateMedia({ colorScheme: "light" });
});

await check("Touch targets are large enough and fields don't make a phone zoom", async () => {
  const phone = await open({ viewport: { width: 390, height: 780 }, hasTouch: true, isMobile: true });
  await phone.goto(home);
  await phone.getByLabel("Name").fill("Sam");
  await phone.getByLabel("Password").fill(password);
  await button(phone, "Sign in").tap();
  await phone.getByText("What would you like").waitFor();
  const small = await phone.evaluate(() => [...document.querySelectorAll("main :is(button, select, textarea)")].filter((node) => node.offsetWidth && node.offsetHeight < 44).map((node) => node.outerHTML));
  assert.deepEqual(small, []);
  for (const name of ["People", "Providers and models"]) {
    await button(phone, "Menu").tap();
    await button(phone, name).tap();
    await phone.getByRole("heading", { level: 1, name }).waitFor();
    if (name === "Providers and models") await button(phone, "Add a provider").tap();
    const menus = await phone.evaluate(() => [...document.querySelectorAll("main select")].map((node) => node.offsetHeight));
    assert.ok(menus.length && menus.every((height) => height >= 44), `${name}: ${menus}`);
  }
  await button(phone, "Menu").tap();
  await phone.locator("nav .list button").first().tap();
  await phone.getByLabel("Chat options").waitFor();
  const options = await phone.getByLabel("Chat options").boundingBox();
  assert.ok(options.height >= 44 && options.width >= 44, JSON.stringify(options));
  const zooming = await phone.evaluate(() => [...document.querySelectorAll("main :is(select, textarea, input)")].filter((node) => parseFloat(getComputedStyle(node).fontSize) < 16).length);
  assert.equal(zooming, 0);
  await shot(phone, "phone");
  await phone.context().close();
});

await check("A menu looks like one and works from the keyboard", async () => {
  await page.setViewportSize({ width: 1200, height: 850 });
  await button(page, "People").click();
  const role = page.getByLabel("Role");
  for (const colorScheme of ["light", "dark"]) {
    await page.emulateMedia({ colorScheme });
    assert.match(await role.evaluate((node) => getComputedStyle(node).backgroundImage), /gradient/, "the arrow");
    await shot(page, "menu-" + colorScheme);
  }
  await page.emulateMedia({ colorScheme: "light" });
  await role.focus();
  assert.notEqual(await role.evaluate((node) => getComputedStyle(node).outlineStyle), "none");
  // The first letter picks an entry in every browser. Arrow keys open the list on a Mac.
  await page.keyboard.press("a");
  assert.equal(await role.inputValue(), "admin");
});

await check("Signing out clears the notice and the page's name", async () => {
  await page.setViewportSize({ width: 1200, height: 850 });
  await button(page, "People").click();
  await page.getByText("Sam (you)").waitFor();
  await button(page, "Sign out Sam").click();
  await page.getByRole("heading", { name: "Sign in" }).waitFor();
  assert.equal(await page.title(), "localGPT Home");
  assert.equal(await page.locator(".notice").textContent(), "");
});

await check("A wrong password is explained and can be typed again at once", async () => {
  await page.getByLabel("Name").fill("Sam");
  await page.getByLabel("Password").fill("not the password");
  await page.keyboard.press("Enter");
  await page.getByText("don’t match").waitFor();
  assert.ok(await button(page, "Sign in").isEnabled());
  // Typing goes on in the field, so the next Return sends the corrected password.
  await page.keyboard.press("ControlOrMeta+a");
  await page.keyboard.type(password);
  await page.keyboard.press("Enter");
  await button(page, "Sign out Sam").waitFor();
});

await check("No script errors", async () => assert.deepEqual(problems, []));
await browser.close();
provider.close();
console.log(failed ? `${failed} failed` : "All passed");
process.exit(failed ? 1 : 0);

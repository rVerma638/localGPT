// Checks choosing files to search or ask about, and changing a digest, in a real browser.
//
// It needs an empty localGPT Home with made-up data and Playwright:
//   node Tests/Browser/choices.js "<setup link from the app>"
// Never point it at a home in use: it creates an account. It sends nothing outside this Mac.
const { [process.env.BROWSER || "chromium"]: chromium } = require("playwright");
const http = require("http");

// A stand-in provider that only lists a model. No question is sent.
const provider = http.createServer((request, response) => response.end('{"data":[{"id":"family-large"}]}'));

let failed = 0;
const check = (name, passed) => { console.log(`${passed ? "ok  " : "FAIL"} ${name}`); if (!passed) failed++; };

(async () => {
  await new Promise((ready) => provider.listen(0, "127.0.0.1", ready));
  const browser = await chromium.launch();
  const page = await browser.newPage();
  page.setDefaultTimeout(8000);
  const errors = [];
  page.on("pageerror", (error) => errors.push(String(error)));
  const button = (name, within = page) => within.getByRole("button", { name, exact: true });

  await page.goto(process.argv[2]);
  await page.getByLabel("Your name").fill("Sam");
  await page.getByLabel("Password, at least").fill("correct horse battery");
  await page.getByLabel("Password again").fill("correct horse battery");
  await button("Create account").click();

  // The provider form has two sets of words: the later one came with the clearer provider setup.
  const type = page.locator("select[name=type]");
  await type.waitFor();
  await type.selectOption({ label: (await type.locator("option").allTextContents()).find((label) => /^(Other \(|Another provider)/.test(label)) });
  await page.getByLabel("Name", { exact: true }).fill("Home test");
  await page.getByLabel("Web address").fill(`http://127.0.0.1:${provider.address().port}/v1`);
  await page.getByLabel("API key", { exact: true }).fill("made-up-key");
  await page.getByRole("button", { name: /^(Test and save|Connect)$/ }).click();
  await page.getByRole("checkbox", { name: /family.large/i }).check();
  await page.getByText("1 of 1 models on").waitFor();

  await button("Files and facts").click();
  const text = (name, content) => ({ name, mimeType: "text/plain", buffer: Buffer.from(content) });
  await page.getByLabel("Choose files").setInputFiles([
    text("Week.md", "- [ ] renew the lantern permit\n"), text("Trip.md", "- [ ] pack the lantern\n"), text("old.yaml", "lamp: lantern\n")]);
  await page.getByText("Added old.yaml").waitFor();

  const search = page.locator("form.search"), found = search.locator(".files li");
  await page.getByLabel("Search files and facts").fill("lantern");
  await button("Search").click();
  await found.nth(2).waitFor();
  check("a search covers everything at first", await found.count() === 3);
  await search.getByText("Choose which to search").click();
  check("nothing chosen offers nothing to ask", !await button("Ask about these").isVisible());
  await search.getByRole("checkbox", { name: /Trip/ }).check();
  check("a new choice clears the earlier results", await found.count() === 0);
  await button("Search").click();
  await found.first().waitFor();
  check("a search stays in the chosen file", await found.count() === 1 && (await found.textContent()).includes("Trip.md"));
  await button("Ask about these").click();
  await button("Add photos, files and more").click();
  await button("Files in Home (1)").click();
  check("the chat asks about the chosen file", await page.locator(".picker").getByRole("checkbox", { name: /Trip/ }).isChecked()
    && !await page.locator(".picker").getByRole("checkbox", { name: /Week/ }).isChecked());

  await button("Digests").click();
  const making = page.locator("form", { hasText: "Save digest" });
  await making.getByLabel("Name").fill("Week");
  await making.getByRole("checkbox", { name: /Week/ }).check();
  await button("Save digest").click();
  await button("Edit").click();
  const editing = page.locator("form", { hasText: "Save changes" });
  check("the form starts with what the digest covers", await editing.getByLabel("Name").inputValue() === "Week"
    && await editing.getByRole("checkbox", { name: /Week/ }).isChecked() && !await editing.getByRole("checkbox", { name: /Trip/ }).isChecked());
  await page.waitForTimeout(6000);
  check("the page's own refresh leaves the form open", await editing.isVisible());
  await editing.getByLabel("Name").fill("Trip");
  await editing.getByRole("checkbox", { name: /Week/ }).uncheck();
  await editing.getByRole("checkbox", { name: /Trip/ }).check();
  await button("Save changes").click();
  await editing.waitFor({ state: "detached" });
  await button("Run now").click();
  await page.getByText("pack the lantern").waitFor();
  check("a run uses the changed digest", !await page.getByText("renew the lantern permit").isVisible());
  await button("Edit").click();
  await button("Save changes").click();
  await editing.waitFor({ state: "detached" }).catch(() => {});
  check("saving without a change closes the form too", await editing.count() === 0);
  check("no script errors", !errors.length);
  if (errors.length) console.log(errors);
  await browser.close();
  process.exit(failed ? 1 : 0);
})().catch((error) => { console.error(error); process.exit(1); });

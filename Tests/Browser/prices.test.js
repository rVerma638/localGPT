const { assert, eventually, workflow } = require("./helper");

const priceRow = (person, name) => person.page.locator("section", { has: person.page.getByRole("heading", { name: "Prices" }) }).getByRole("listitem").filter({ hasText: name });
const person = (viewer, name) => viewer.page.locator("section", { has: viewer.page.getByRole("heading", { name, exact: true }) });

/// Fills in the open form. The stand-in reports 11 tokens read and 7 written for every answer.
async function enter(viewer, currency, input, output, source = "An invented price list") {
  await viewer.page.getByLabel("Currency, as three letters").fill(currency);
  await viewer.page.getByLabel("Price for a million tokens read").fill(input);
  await viewer.page.getByLabel("Price for a million tokens written").fill(output);
  await viewer.page.getByLabel("Where this price comes from").fill(source);
  await viewer.page.getByLabel("Where this price comes from").press("Enter");
}
/// Starts a chat with the model of this name and waits for the answer.
async function ask(viewer, model, text) {
  await viewer.goTo("New chat");
  const picker = viewer.page.getByLabel("Model", { exact: true });
  await picker.selectOption({ label: await picker.getByRole("option", { name: model }).textContent() });
  await viewer.send(text);
  await viewer.text("Hello from the stand-in.").waitFor();
}

workflow("Prices give estimates, and what is unknown is never shown as free", async (home) => {
  const owner = await home.furnish();
  await owner.page.getByRole("checkbox", { name: /family[- ]small/i }).check();
  await eventually("both models are on", async () => (await owner.api("GET", "/models")).body.length === 2);
  const kim = await home.member(owner);
  await kim.goTo("New chat");
  await ask(kim, /large/i, "A private question");
  await ask(kim, /small/i, "Another private question");

  await owner.goTo("Usage and activity");
  const sam = person(owner, "Sam"), hers = person(owner, "Kim");
  await hers.getByText("Estimated cost: unknown, because no price is entered").waitFor();
  assert.equal(await sam.getByText(/cost/i).count(), 0, "without messages there is nothing to estimate");
  await priceRow(owner, "Family Large").getByText("Price unknown").waitFor();

  // 11 × 100,000 + 7 × 200,000 for a million is 2.50.
  await priceRow(owner, "Family Large").getByRole("button", { name: /^Add a price/ }).press("Enter");
  await eventually("the keyboard is in the form", () => owner.page.getByLabel("Currency, as three letters").evaluate((node) => node === document.activeElement));
  await enter(owner, "usd", "100000", "200000");
  await hers.getByText("Estimated cost: USD 2.50", { exact: true }).waitFor();
  await hers.getByText("Not included, because their price is unknown: 1 message.").waitFor();
  await priceRow(owner, "Family Large").getByText("Per million tokens: USD 100000 read, USD 200000 written").waitFor();
  await priceRow(owner, "Family Large").getByText("From An invented price list, entered").waitFor();
  await eventually("the keyboard goes on from the row", () => priceRow(owner, "Family Large").evaluate((node) => node.contains(document.activeElement)));

  // Another currency stays apart.
  await priceRow(owner, "Family Small").getByRole("button", { name: /^Add a price/ }).click();
  assert.equal(await owner.page.getByLabel("Price for a million tokens read").inputValue(), "", "no price is suggested");
  await enter(owner, "EUR", "0", "500000");
  await hers.getByText("Estimated cost: EUR 3.50 and USD 2.50", { exact: true }).waitFor();
  assert.equal(await hers.getByText(/Not included/).count(), 0);
  await hers.getByText("By model").click();
  await hers.getByText(/Family Large.*18 tokens in 1 message, about USD 2\.50/).waitFor();
  await hers.getByText(/Family Small.*18 tokens in 1 message, about EUR 3\.50/).waitFor();

  // An edit starts from what is there. A wrong one changes nothing and says why.
  await priceRow(owner, "Family Large").getByRole("button", { name: /^Edit the price/ }).click();
  assert.equal(await owner.page.getByLabel("Price for a million tokens written").inputValue(), "200000");
  await enter(owner, "USD", "0,15", "1");
  await owner.page.getByText("Enter each price per million tokens as a number with a point, such as 0.15.").waitFor();
  assert.equal(await owner.page.getByLabel("Price for a million tokens read").inputValue(), "0,15", "what was typed stays");
  await enter(owner, "U1", "1", "1");
  await owner.page.getByText("Enter the currency’s three letters, such as USD.").waitFor();
  await hers.getByText("Estimated cost: EUR 3.50 and USD 2.50", { exact: true }).waitFor();
  await enter(owner, "USD", "1", "1");
  await hers.getByText("Estimated cost: EUR 3.50 and less than USD 0.0001").waitFor();

  await owner.pressTwice("Remove", "Remove this price?", priceRow(owner, "Family Large"));
  await priceRow(owner, "Family Large").getByText("Price unknown").waitFor();
  await hers.getByText("Estimated cost: EUR 3.50", { exact: true }).waitFor();
  await hers.getByText("Not included, because their price is unknown: 1 message.").waitFor();
  assert.deepEqual((await owner.api("GET", "/admin/rates")).body.map(({ rate }) => rate.currency), ["EUR"]);

  // A stopped reply may have cost more than arrived.
  await kim.goTo("New chat");
  await kim.send("[hold] And this?");
  await kim.text("The first part").waitFor();
  await kim.stopReply();
  await kim.button("Send again").waitFor();
  await owner.goTo("Your account");
  await owner.goTo("Usage and activity");
  await hers.getByText(/^Estimated cost: EUR [\d.,]+ to EUR [\d.,]+$/).waitFor();

  // Amounts only, also in what the page was sent.
  assert.equal(await owner.page.getByText(/private question|And this/).count(), 0);
  assert.ok(!JSON.stringify((await owner.api("GET", "/admin/usage")).body).includes("private question"));

  // On a phone.
  await owner.page.setViewportSize({ width: 320, height: 640 });
  await priceRow(owner, "Family Small").getByRole("button", { name: /^Edit the price/ }).click();
  await owner.page.getByLabel("Where this price comes from").scrollIntoViewIfNeeded();
  assert.equal(await owner.page.evaluate(() => { const node = document.querySelector(".scroll"); return node.scrollWidth - node.clientWidth; }), 0, "it fits");
  await owner.button("Cancel").press("Enter");
  assert.equal(await owner.page.getByLabel("Currency, as three letters").count(), 0);
});

workflow("Prices and costs are for admins, and end with the role", async (home) => {
  const owner = await home.furnish();
  const kim = await home.member(owner);
  assert.equal(await kim.button("Usage and activity").count(), 0);
  for (const where of ["/admin/rates", "/admin/usage"]) assert.equal((await kim.api("GET", where)).status, 403);
  await owner.goTo("People");
  await owner.button("Make admin", owner.personRow("Kim")).click();
  await owner.button("Make member", owner.personRow("Kim")).waitFor();
  await kim.reload();
  await kim.goTo("Usage and activity");
  await priceRow(kim, "Family Large").getByRole("button", { name: /^Add a price/ }).click();
  await enter(kim, "USD", "2", "4");
  await priceRow(kim, "Family Large").getByText("USD 2 read, USD 4 written").waitFor();

  // The role ends while the form is open. Nothing is saved, and the page goes.
  await priceRow(kim, "Family Large").getByRole("button", { name: /^Edit the price/ }).click();
  assert.equal((await owner.api("PATCH", "/admin/people/" + (await owner.api("GET", "/admin/people")).body.people.find(({ person }) => person.name === "Kim").person.id, { role: "member" })).status, 200);
  await enter(kim, "USD", "9", "9");
  await kim.newChatPage.waitFor({ timeout: 25_000 });
  assert.equal(await kim.page.getByText(/USD/).count(), 0);
  assert.equal((await owner.api("GET", "/admin/rates")).body[0].rate.input, "2");
});

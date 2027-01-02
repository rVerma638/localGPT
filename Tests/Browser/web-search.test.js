// Searching the web before an answer. The search service and the model are stand-ins.
const { SEARCH_KEY, assert, workflow } = require("./helper");

const row = (person) => person.page.locator('[data-row="web"]');
const found = { results: [
  { title: "Detroit <b>weather</b>", url: "https://weather.example/detroit", content: "Snow." },
  { title: "Trap", url: "javascript:window.hacked=1", content: "x" },
  { title: "Another page", url: "https://news.example/a", content: "Storm." },
] };

async function saveKey(person, key) {
  await person.page.getByLabel("API key", { exact: true }).fill(key);
  await person.button("Save key", row(person)).click();
}

workflow("An admin adds a search key and turns web search on, and a reply shows its pages", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  await owner.goTo("Features");
  assert.equal(await owner.button("Turn on", row(owner)).count(), 0, "a key comes first");
  await owner.text("1,000 free searches a month").waitFor();
  await page.getByLabel("Search service").selectOption({ label: "Brave" });
  await owner.text("keeps the search words for 90 days").waitFor();
  await page.getByLabel("Search service").selectOption({ label: "Tavily" });
  await saveKey(owner, "not-the-right-key");
  await owner.text("The search service didn’t accept the key.").waitFor();
  await saveKey(owner, SEARCH_KEY);
  await owner.text("Searches with Tavily.").waitFor();
  await owner.pressTwice("Turn on", "Turn on for this home?", row(owner));
  await owner.text("Web search is on.").waitFor();
  await owner.picture("web-search-features", { fullPage: true });

  home.provider.found = found;
  await owner.ask("Do I need a coat? [web Detroit weather]");
  await owner.text("Home searched the web for “Detroit weather” with Tavily.").waitFor();
  const pages = page.getByRole("list", { name: "Web pages" }).getByRole("link");
  assert.deepEqual(await pages.allTextContents(), ["W1 · Detroit <b>weather</b>"], "only the page that the reply cites");
  const marker = page.getByRole("link", { name: "Page 1: Detroit <b>weather</b>" });
  assert.equal(await marker.getAttribute("href"), "https://weather.example/detroit");
  assert.equal(await marker.getAttribute("rel"), "noopener noreferrer");
  await owner.text("[W9?]").waitFor();
  assert.equal(await page.evaluate(() => window.hacked), undefined);
  await owner.picture("web-search-reply");
  assert.match((await owner.exportChat("Markdown")).text, /\[W1\] .*<https:\/\/weather\.example\/detroit>/);
  await owner.reload();
  await owner.text("Home searched the web for “Detroit weather” with Tavily.").waitFor();

  // Nothing is searched for when the question doesn't need it, and a failure still gets an answer.
  const before = home.provider.searches.length;
  await owner.ask("Write a poem");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.equal(home.provider.searches.length, before);
  home.provider.found = 432;
  await owner.ask("Any news? [web news]");
  await owner.text("the search didn’t work.").waitFor();
  await owner.goTo("Features");
  await owner.text("credit for this month is used up").waitFor();

  await owner.pressTwice("Remove key", "Remove it and stop searching?", row(owner));
  await owner.text("The key is removed.").waitFor();
  assert.equal((await owner.api("GET", "/features")).body.web, false);
  await owner.goTo("Usage and activity");
  for (const line of ["Sam saved a key for searching the web with Tavily", "Sam turned on web search", "Sam removed the key for searching the web with Tavily"]) await owner.text(line).waitFor();
});

const { assert, workflow } = require("./helper");

workflow("A file and a corrected fact answer with their sources", async (home) => {
  const owner = await home.furnish();
  const { page } = owner;
  await owner.addFile("Boiler.txt", "The boiler code is 4417.\nThe filter is changed every spring.");
  await page.getByLabel("Name", { exact: true }).last().fill("Bins");
  await page.getByLabel("Fact", { exact: true }).fill("The bins go out on Tuesday.");
  await owner.button("Save fact").click();
  await owner.button("Edit", owner.fileRow("Bins")).click();
  await owner.fileRow("Bins").getByLabel(/^Fact/).fill("The bins go out on Friday.");
  await owner.button("Save correction").click();
  await owner.button("Save correction").waitFor({ state: "detached" });
  await page.getByLabel("Search files and facts").fill("bins");
  await owner.button("Search").click();
  await owner.text("The bins go out on Friday.").waitFor();
  assert.equal(home.provider.requests.length, 0, "files are added and searched on this Mac");

  await owner.goTo("New chat");
  await owner.button("Ask files").click();
  await page.getByRole("checkbox", { name: /Boiler/ }).check();
  // A single file is asked about as a whole, so only a choice of two can lack a match.
  await page.getByRole("checkbox", { name: /Bins/ }).check();
  await owner.message.fill("Which zebras?");
  await owner.message.press("Enter");
  await owner.alert.waitFor();
  assert.equal(home.provider.requests.length, 0, "nothing is sent without a match");
  await page.getByRole("checkbox", { name: /Bins/ }).uncheck();
  await owner.send("What is the boiler code?");
  await page.getByLabel("Sources").waitFor();
  await owner.text("matches nothing in your files").waitFor();
  assert.ok(!home.provider.requests[0].includes("Friday"), "only the chosen file is sent");
  await owner.button("S1").click();
  await page.getByRole("dialog").getByText("The boiler code is 4417.").waitFor();
  await page.keyboard.press("Escape");
  await page.getByRole("dialog").waitFor({ state: "detached" });

  await owner.goTo("Files and facts");
  await owner.pressTwice("Remove", "Remove it for good?", owner.fileRow("Boiler.txt"));
  await owner.fileRow("Boiler.txt").waitFor({ state: "detached" });
  await owner.openChat("What is the boiler code?");
  await owner.text("can’t be continued").waitFor();
  assert.equal(home.provider.requests.length, 1);
});

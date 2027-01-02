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
  await owner.filesInHome();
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

workflow("Saved web pages and older text files give their words, and a picture without words says why not", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  await owner.goTo("Files and facts");
  await page.getByLabel("Choose files").setInputFiles([
    { name: "Boiler.html", mimeType: "text/html", buffer: Buffer.from("<html><style>p { color: red }</style><p>The boiler &amp; heron code is 4417.</p></html>") },
    { name: "Cafe.txt", mimeType: "text/plain", buffer: Buffer.from("The café opens at nine.", "latin1") },
    { name: "Blank.png", mimeType: "image/png", buffer: Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==", "base64") }]);
  // Only a Mac can look for words in a picture.
  await page.getByText(/^Blank\.png: (No text could be read in this picture|This file is not text, a PDF or a photo)\./).waitFor();
  await owner.button("Cafe.txt").click();
  await page.getByRole("dialog").getByText("The café opens at nine.").waitFor();
  await page.keyboard.press("Escape");
  await owner.button("Boiler.html").click();
  await page.getByRole("dialog").getByText("The boiler & heron code is 4417.", { exact: true }).waitFor();
  await page.keyboard.press("Escape");
  await owner.picture("files-other-forms");
});

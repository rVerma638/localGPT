const { assert, eventually, workflow } = require("./helper");

const going = ({ page }) => page.getByRole("list", { name: "Photos for your next question" }).getByRole("img");
const goes = (person, number) => eventually(number + " photos are there", async () => await going(person).count() === number);
const replies = (person, number) => eventually("the reply is there", async () => {
  const { messages } = await person.savedChat();
  return messages.length === 2 * number && messages.at(-1).state !== "pending" && await person.button("Send").count();
});
const bytes = (address) => Buffer.from(address.split(",")[1], "base64");

/// A made-up photo. A JPEG also says where it was taken, as a phone's does.
async function photo({ page }, name, width, height, type = "image/jpeg") {
  const address = await page.evaluate(([width, height, type]) => {
    const canvas = document.createElement("canvas");
    Object.assign(canvas, { width, height });
    const paper = canvas.getContext("2d");
    paper.fillStyle = "#286";
    paper.fillRect(0, 0, width / 2, height);
    return canvas.toDataURL(type);
  }, [width, height, type]);
  let buffer = bytes(address);
  if (type === "image/jpeg") {
    const place = Buffer.from("Exif\0\0made-up place 51.5N"), head = Buffer.from([0xff, 0xe1, 0, place.length + 2]);
    buffer = Buffer.concat([buffer.subarray(0, 2), head, place, buffer.subarray(2)]);
  }
  return { name, mimeType: type, buffer };
}
const sizeOf = ({ page }, address) => page.evaluate(async (src) => {
  const image = Object.assign(new Image(), { src });
  await image.decode();
  return [image.naturalWidth, image.naturalHeight];
}, address);

workflow("A photo goes with the question, is made smaller, and stays with the chat", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  await owner.goTo("New chat");
  const large = await photo(owner, "Garden.jpg", 3000, 2000), small = await photo(owner, "Leaf.png", 40, 30, "image/png");
  const broken = { name: "Broken.png", mimeType: "image/png", buffer: Buffer.from("not a photo") };
  await owner.openAdd();
  const [chooser] = await Promise.all([page.waitForEvent("filechooser"), owner.button("Photos or files").click()]);
  await chooser.setFiles([broken, large, small]);
  await goes(owner, 2);
  await owner.text("Broken.png: This browser can’t open this photo.").waitFor();
  await owner.text("Nothing is sent until you press Send. Then your photos go to the model’s provider.").waitFor();
  assert.equal(await owner.button("Send").isDisabled(), true, "a photo needs a question");
  assert.equal(home.provider.photos.length, 0);
  await owner.picture("photos-new");
  await owner.button("Take out Leaf.png").click();
  await goes(owner, 1);

  await owner.send("What grows here?");
  await replies(owner, 1);
  assert.deepEqual(home.provider.requests, ["What grows here?"]);
  const [[sent]] = home.provider.photos;
  assert.ok(sent.startsWith("data:image/jpeg;base64,"));
  assert.deepEqual(await sizeOf(owner, sent), [1568, 1045]);
  assert.ok(large.buffer.includes("made-up place") && !bytes(sent).includes("made-up place"), "the place stays here");
  await goes(owner, 0);

  // It is still there after a reload, opens larger, and goes along with the next question.
  await owner.reload();
  const shown = owner.questions.first().getByRole("button", { name: "Photo 1" });
  await shown.click();
  const dialog = page.getByRole("dialog", { name: "Photo 1" });
  assert.equal(await dialog.getByRole("img").evaluate((image) => image.src), sent);
  await owner.picture("photos-large");
  await page.keyboard.press("Escape");
  await dialog.waitFor({ state: "detached" });
  await owner.send("And on the left?");
  await replies(owner, 2);
  assert.deepEqual(home.provider.photos[1], [sent]);
  assert.match((await owner.exportChat("Markdown")).text, /1 photo went with this question/);
  const { messages } = await owner.savedChat();
  assert.equal((await owner.api("DELETE", "/chats/" + (await owner.savedChat()).chat.id)).status, 204);
  assert.equal((await owner.api("GET", "/photos/" + messages[0].photos[0])).status, 404);
});

workflow("A model that can’t see photos is named as the likely reason, and the photos can go elsewhere", async (home) => {
  const owner = await home.furnish();
  await owner.goTo("New chat");
  await owner.adding.setInputFiles([await photo(owner, "Garden.jpg", 300, 200)]);
  await goes(owner, 1);
  await owner.send("What is this? [blind]");
  await owner.text("This model may not be able to see them.").waitFor();
  await replies(owner, 1);
  const sent = home.provider.photos[0];
  await owner.button("Send again").click();
  await replies(owner, 2);
  assert.deepEqual(home.provider.photos[1], sent, "the same photo, and the failed question's isn't sent twice");
  await owner.button("Edit question").click();
  await goes(owner, 1);
  await owner.button("Take out photo 1").click();
  await owner.message.fill("");
  await owner.button("Ask in a new chat").click();
  await owner.newChatPage.waitFor();
  await goes(owner, 1);
  await owner.message.fill("What is this?");
  await owner.message.press("Enter");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.deepEqual(home.provider.photos.at(-1), sent);
});

workflow("Photos and files can be pasted and dropped, up to four photos", async (home) => {
  const owner = await home.furnish(), { page } = owner;
  await owner.goTo("New chat");
  const give = (kind, target, files, words) => target.evaluate((node, [kind, files, words]) => {
    const data = new DataTransfer();
    for (const { name, type, content } of files) data.items.add(new File([Uint8Array.from(atob(content), (letter) => letter.charCodeAt(0))], name, { type }));
    if (words) data.setData("text/plain", words);
    const event = kind === "paste" ? new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }) : new DragEvent("drop", { dataTransfer: data, bubbles: true, cancelable: true });
    node.dispatchEvent(event);
    return event.defaultPrevented;
  }, [kind, files.map(({ name, mimeType, buffer }) => ({ name, type: mimeType, content: buffer.toString("base64") })), words]);
  const one = await photo(owner, "One.png", 30, 30, "image/png");
  assert.equal(await give("paste", owner.message, [one]), true);
  await goes(owner, 1);
  assert.equal(await give("paste", owner.message, [one], "copied words"), false, "text that comes with a picture of itself is pasted as text");
  const notes = { name: "Notes.txt", mimeType: "text/plain", buffer: Buffer.from("The boiler code is 4417.") };
  assert.equal(await give("drop", page.locator("main .scroll"), [one, notes, one, one, one]), true);
  await owner.text("One.png: A question can have up to 4 photos.").waitFor();
  await goes(owner, 4);
  await owner.button("Take out Notes.txt").waitFor();
  await owner.send("What is the boiler code?");
  await owner.page.getByLabel("Sources").waitFor();
  assert.equal(home.provider.photos[0].length, 4);
});

workflow("Photos fit a small phone, in the dark", async (home) => {
  await home.furnish();
  const phone = await home.person("Sam", { viewport: { width: 320, height: 640 }, hasTouch: true, colorScheme: "dark" }), { page } = phone;
  await phone.signIn();
  await phone.newChatPage.waitFor();
  await phone.openAdd();
  await phone.adding.setInputFiles(await Promise.all(["A", "B", "C", "D"].map((name) => photo(phone, name + ".jpg", 800, 600))));
  await goes(phone, 4);
  await phone.picture("photos-phone");
  for (const button of await page.getByRole("button", { name: /^Take out/ }).all()) {
    const { width, height } = await button.boundingBox();
    assert.ok(width >= 44 && height >= 44, `a button is ${width} × ${height}`);
  }
  const wide = () => page.evaluate(() => [document.documentElement, ...document.querySelectorAll(".compose, .compose *, .scroll")].filter((node) => node.scrollWidth > node.clientWidth + 1 && !["inline", "none"].includes(getComputedStyle(node).display) && !["input", "select"].includes(node.localName)).map((node) => node.className || node.localName));
  assert.deepEqual(await wide(), []);
  await phone.send("What is this?");
  await replies(phone, 1);
  await phone.picture("photos-phone-sent");
  assert.deepEqual(await wide(), []);
});

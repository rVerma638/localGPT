const { assert, workflow } = require("./helper");

const pages = ["New chat", "Files and facts", "Digests", "Providers and models", "People", "Usage and activity", "Backup", "Your account"];

for (const [device, width] of [["phone", 390], ["small phone", 320], ["tablet", 820]]) {
  workflow(`Every page fits a ${device}`, async (home) => {
    const owner = await home.furnish();
    await owner.addFile("A file with quite a long name that has to wrap somewhere.txt", "One line.");
    await owner.page.setViewportSize({ width, height: 800 });
    const fits = async (where) => {
      const wide = await owner.page.evaluate(() => document.documentElement.scrollWidth - innerWidth);
      assert.ok(wide <= 0, `${where} is ${wide} points too wide at ${width}`);
    };
    for (const page of pages) { await owner.goTo(page); await fits(page); }
    await owner.ask("Show it [markdown]");
    await owner.text("The end.").waitFor();
    await fits("a reply with a table and code");
  });
}

workflow("Dark mode is dark, with readable text", async (home) => {
  const owner = await home.furnish();
  const read = () => owner.page.evaluate(() => {
    // Drawn on a canvas, because browsers write colors in several ways.
    const light = (color) => {
      const context = Object.assign(document.createElement("canvas"), { width: 1, height: 1 }).getContext("2d");
      context.fillStyle = color;
      context.fillRect(0, 0, 1, 1);
      const [red, green, blue] = context.getImageData(0, 0, 1, 1).data;
      return (red * 0.2126 + green * 0.7152 + blue * 0.0722) / 255;
    };
    const style = getComputedStyle(document.body);
    return { back: light(style.backgroundColor), text: light(style.color) };
  });
  for (const [colorScheme, sign] of [["light", 1], ["dark", -1]]) {
    await owner.page.emulateMedia({ colorScheme });
    const { back, text } = await read();
    assert.ok((back - text) * sign > 0.5, `${colorScheme}: background ${back}, text ${text}`);
  }
});

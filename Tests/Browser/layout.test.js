const { assert, eventually, workflow } = require("./helper");

const pages = ["New chat", "Files and facts", "Projects", "Digests", "Providers and models", "People", "Features", "Usage and activity", "Backup", "Your account"];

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

for (const width of [320, 390, 1200]) {
  workflow(`The model picker is easy to reach and read at ${width}`, async (home) => {
    const owner = await home.furnish();
    await owner.turnOnModel(/family[- ]small/i);
    await eventually("both models are on", async () => (await owner.api("GET", "/models")).body.length === 2);
    // Another first letter, so one key can choose it.
    await owner.page.route("**/api/models", async (route) => {
      const response = await route.fetch();
      await route.fulfill({ response, json: (await response.json()).map((model) => ({ ...model, trial: 1, label: model.model === "family-small" ? "Quick" : model.label })) });
    });
    await owner.page.setViewportSize({ width, height: 700 });
    await owner.goTo("New chat");
    const picker = owner.page.getByLabel("Model", { exact: true });
    await picker.selectOption({ index: 0 });
    const { height, inside, room, apart } = await picker.evaluate((node) => {
      const box = node.getBoundingClientRect(), holder = node.closest(".box").getBoundingClientRect(), style = getComputedStyle(node);
      const context = document.createElement("canvas").getContext("2d");
      context.font = style.font;
      const others = [...node.closest(".box").querySelectorAll("button, textarea")].filter((other) => other.offsetWidth).map((other) => other.getBoundingClientRect());
      return {
        height: box.height,
        inside: box.left >= holder.left && box.right <= holder.right && box.top >= holder.top && box.bottom <= Math.min(holder.bottom, innerHeight),
        room: node.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight) - context.measureText(node.selectedOptions[0].text).width,
        apart: others.every((other) => other.right <= box.left || other.left >= box.right || other.bottom <= box.top || other.top >= box.bottom),
      };
    });
    if (width < 760) assert.ok(height >= 44, `the picker is ${height} tall`);
    assert.ok(inside, "the picker is inside the message box and the window");
    assert.ok(apart, "nothing covers the picker");
    assert.ok(room >= 0, `the model's name is cut by ${-room}`);
    // By keyboard alone: the first letter picks a model in every browser. Arrow keys open the list on a Mac.
    await picker.focus();
    assert.notEqual(await picker.evaluate((node) => getComputedStyle(node).outlineStyle), "none");
    await owner.page.keyboard.press("q");
    assert.match(await picker.evaluate((node) => node.selectedOptions[0].text), /^Quick · Stand-in$/);
    await owner.send("Hello");
    await owner.text("Hello from the stand-in.").waitFor();
    assert.equal((await owner.savedChat()).chat.model, "family-small");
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

const { assert, workflow } = require("./helper");

workflow("Signing in and chatting need only the keyboard", async (home) => {
  const owner = await home.furnish();
  const { keyboard } = owner.page;
  await owner.button("Sign out Sam").press("Enter");
  await owner.signInPage.waitFor();
  // The first field has the focus already.
  await keyboard.type("Sam");
  await keyboard.press("Tab");
  await keyboard.type("not my password");
  await keyboard.press("Enter");
  await owner.alert.waitFor();
  await keyboard.press("ControlOrMeta+A");
  await keyboard.type(owner.password);
  await keyboard.press("Enter");
  await owner.newChatPage.waitFor();
  await owner.goTo("People");
  await keyboard.press("Alt+KeyN");
  await owner.newChatPage.waitFor();
  await keyboard.type("Hello");
  await keyboard.press("Shift+Enter");
  await keyboard.type("on two lines");
  assert.equal(home.provider.requests.length, 0);
  await keyboard.press("Enter");
  await owner.text("Hello from the stand-in.").waitFor();
  assert.deepEqual(home.provider.requests, ["Hello\non two lines"]);
});

# Browser tests

These drive localGPT Home in Chromium or WebKit, the engine Safari uses. Each test starts its own server, stand-in provider and temporary folder. They use synthetic data only, send nothing to a real provider, and never open the real home or the Keychain.

## Run them

Install Playwright once. This downloads two browsers.

    npm ci --prefix Tests/Browser
    (cd Tests/Browser && npx playwright install chromium webkit)

Then, from the top folder:

    bash scripts/test-browser.sh
    BROWSER=webkit bash scripts/test-browser.sh
    bash scripts/test-browser.sh --test-name-pattern "wrong key"

- `SCREENSHOTS=/some/folder` saves a picture of every open browser when a test fails.
- `HOME_TEST_SERVER=/path/to/server` uses a server built elsewhere. It takes a folder and a port, as [HomeTestServer](../../Sources/HomeTestServer/main.swift) does.

WebKit here is not Safari itself. Check clicks that ask for confirmation, printing and downloads in Safari too.

## Add or change one

- [helper.js](helper.js) holds every shared step and selector in `Person`. When a label on the page changes, change it there.
- [network.js](network.js) stands in for the private network that other devices come through. Its `browser` holds the options for `home.person`.
- `workflow(name, body)` gives a test a home of its own. At the end it fails if a page reported an error, if the provider's key reached a browser, or if the server printed a key, a password or a question.
- Put `[hold]` in a question to keep its reply open until `home.provider.release()`. `[markdown]` returns hostile Markdown. `[code]` starts a code block and is held inside it.
- `home.server.kill()` is a crash. `home.server.start()` then opens the same data again.
- With `{ desktop: true }` the server has invented localGPT.app data. A file `desktop-answer` in its folder says what the person at the Mac does when macOS asks for permission: `wait`, `refuse` or `missing`. Without the file they agree.
- A test marked `todo` runs but can't fail the suite. Remove the mark once its fix is in.
- A script that runs by itself, such as [access.js](access.js), takes the setup link of an empty home, reads `BROWSER` and ends with an error code on failure. [scripts.test.js](scripts.test.js) runs every such script in this folder. Its lines that start with `note` or `result` appear in the output even when it passes. [chat.js](chat.js) ends with a `result` line: the browser's version, how many checks ran, the first that failed and where it stopped.

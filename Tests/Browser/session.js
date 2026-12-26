// Checks that an answer which arrives after its person signed out never reaches the next person in the same tab,
// that a model which was turned off is never swapped for another one, and that slow or lost answers don't lose, hide
// or repeat what someone did.
//
// It needs an empty localGPT Home with made-up data and Playwright:
//   node Tests/Browser/session.js '<setup link from the app>'
// Never point it at a home in use: it creates accounts. It sends nothing outside this Mac.
// Set BROWSER=webkit to use WebKit.
const { [process.env.BROWSER || 'chromium']: engine } = require('playwright');
const http = require('http');
const url = process.argv[2],
  home = new URL('/', url).href;

// A stand-in provider that answers at once and counts the questions.
let sent = 0;
const fake = http.createServer((request, response) => {
  request.resume().on('end', () => {
    if (request.url === '/v1/models') return response.end('{"data":[{"id":"family-large"},{"id":"family-small"}]}');
    sent++;
    response.writeHead(200, { 'content-type': 'text/event-stream' });
    response.end(
      'data: {"choices":[{"delta":{"content":"Hello"},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n',
    );
  });
});

const passwords = { Sam: 'correct horse battery', Kim: 'a family password' };
const secret = 'Sams birthday surprise';
let failed = 0;
const check = (name, passed) => {
  console.log(passed ? 'ok  ' : 'FAIL', name);
  if (!passed) failed++;
};

/// Asks the server directly, so the checks don't depend on what the setup pages look like.
async function api(session, method, path, body) {
  const response = await fetch(home + 'api' + path, {
    method,
    headers: { Authorization: 'Bearer ' + session, Origin: new URL(home).origin, 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  });
  if (!response.ok) throw new Error(`${method} ${path}: ${response.status} ${await response.text()}`);
  return response.status === 204 ? null : response.json();
}

(async () => {
  await new Promise((ready) => fake.listen(0, '127.0.0.1', ready));
  const code = new URLSearchParams(new URL(url).hash.slice(1)).get('setup');
  const { session: owner } = await api('', 'POST', '/setup', { code, name: 'Sam', password: passwords.Sam });
  const provider = await api(owner, 'POST', '/admin/providers', {
    name: 'Home test',
    kind: 'compatible',
    address: `http://127.0.0.1:${fake.address().port}/v1`,
    key: 'made-up-key-123456',
  });
  const turn = (model, enabled) => api(owner, 'PUT', `/admin/providers/${provider.id}/models`, { model, enabled });
  await turn('family-large', true);
  const invitation = await api(owner, 'POST', '/admin/people', { name: 'Kim', role: 'member' });
  await api('', 'POST', '/join', { code: invitation.link, password: passwords.Kim });

  const browser = await engine.launch();
  const errors = [];
  /// A tab of its own with nobody signed in.
  const open = async () => {
    const page = await (await browser.newContext({ viewport: { width: 1200, height: 850 } })).newPage();
    page.setDefaultTimeout(8000);
    page.on('pageerror', (error) => errors.push(String(error)));
    await page.goto(home);
    return page;
  };
  const button = (page, name) => page.getByRole('button', { name, exact: true });
  const enter = async (page, name) => {
    await page.getByLabel('Name', { exact: true }).fill(name);
    await page.getByLabel('Password', { exact: true }).fill(passwords[name]);
    await button(page, 'Sign in').click();
    await button(page, 'Sign out ' + name).waitFor();
  };
  const ready = (page) => page.getByText('What would you like').waitFor();
  /// Holds the next request of this kind. `before` holds it on its way to the server, otherwise its answer is held.
  const hold = async (page, method, path, before) => {
    let release, arrived;
    const go = new Promise((done) => (release = done)),
      waiting = new Promise((done) => (arrived = done));
    let taken = false;
    await page.route(home + 'api' + path, async (route) => {
      if (taken || route.request().method() !== method) return route.fallback();
      taken = true;
      const answer = before ? null : await route.fetch();
      arrived();
      await go;
      // GitHub's Intel Mac once never reported the end of a held request. The check that follows decides, not this event.
      const finished = page.waitForEvent('requestfinished', { predicate: (request) => request === route.request(), timeout: 3000 })
        .catch(() => console.log(`note no end reported for ${method} ${path}`));
      await (answer ? route.fulfill({ response: answer }) : route.continue());
      await finished;
      // Time for the page to use what it got.
      await page.waitForTimeout(300);
      release.done();
    });
    return {
      waiting,
      release: () => new Promise((done) => { release.done = done; release(); }),
    };
  };
  const swap = async (page) => {
    await button(page, 'Sign out Sam').click();
    await enter(page, 'Kim');
    await ready(page);
  };

  let page = await open();
  await enter(page, 'Sam');
  await ready(page);
  let held = await hold(page, 'POST', '/messages');
  await page.getByLabel('Message', { exact: true }).fill(secret);
  await page.keyboard.press('Enter');
  await held.waiting;
  await swap(page);
  await held.release();
  check('a sent message stays out of the next person’s chats', !(await page.locator('body').innerText()).includes(secret));

  page = await open();
  held = await hold(page, 'GET', '/chats');
  await enter(page, 'Sam');
  await held.waiting;
  await swap(page);
  await held.release();
  check('a slow chat list stays out of the next person’s chats', !(await page.locator('body').innerText()).includes(secret));

  page = await open();
  await enter(page, 'Sam');
  await ready(page);
  held = await hold(page, 'GET', '/state');
  await page.evaluate(() => dispatchEvent(new Event('focus')));
  await held.waiting;
  await swap(page);
  await held.release();
  // Opening a page draws the menu again for whoever the page thinks is signed in.
  await button(page, 'New chat').click();
  await ready(page);
  await page.waitForTimeout(300);
  check('a late account answer gives the next person no admin pages', !(await button(page, 'People').isVisible()));

  page = await open();
  await enter(page, 'Sam');
  await ready(page);
  held = await hold(page, 'GET', '/state', true);
  await page.evaluate(() => dispatchEvent(new Event('focus')));
  await held.waiting;
  await button(page, 'Sign out Sam').click();
  await enter(page, 'Kim');
  await ready(page);
  // The server now answers that nobody is signed in, which was true of the earlier person only.
  await held.release();
  check('a late answer doesn’t sign the next person out', await button(page, 'Sign out Kim').isVisible());

  // Two files are being added when their owner signs out.
  page = await open();
  await enter(page, 'Sam');
  await ready(page);
  await button(page, 'Files and facts').click();
  held = await hold(page, 'POST', '/files');
  const text = (name) => ({ name, mimeType: 'text/plain', buffer: Buffer.from('A made-up note\n') });
  await page.getByLabel('Choose files').setInputFiles([text('First.txt'), text('Second.txt')]);
  await held.waiting;
  await swap(page);
  await held.release();
  await page.waitForTimeout(700);
  const { files } = await api(await page.evaluate(() => localStorage.getItem('session')), 'GET', '/files');
  check('files still waiting are not added to the next person’s', !files.length);

  // What someone does while the chat list is still loading stays in view.
  page = await open();
  held = await hold(page, 'GET', '/chats');
  await enter(page, 'Sam');
  await held.waiting;
  await button(page, 'New chat').click();
  await ready(page);
  await page.getByLabel('Message', { exact: true }).fill('An early question');
  await page.keyboard.press('Enter');
  await page.getByText('Hello').waitFor();
  await held.release();
  check('a question asked during a slow start stays in view', await page.locator('main').getByText('Hello').isVisible());
  const listed = (title) => page.locator('nav .list').getByRole('button', { name: title, exact: true }).count();
  check('its chat is listed once, beside the earlier ones', (await listed('An early question')) === 1 && (await listed(secret)) === 1);

  page = await open();
  held = await hold(page, 'GET', '/chats');
  await enter(page, 'Sam');
  await held.waiting;
  await button(page, 'Your account').click();
  await button(page, 'Sign out other browsers').waitFor();
  await held.release();
  check('a page opened during a slow start stays open', await button(page, 'Sign out other browsers').isVisible());
  check('and the chats are listed', (await listed(secret)) === 1);

  page = await open();
  await enter(page, 'Sam');
  await ready(page);
  held = await hold(page, 'POST', '/messages');
  await page.getByLabel('Message', { exact: true }).fill('A question from before');
  await page.keyboard.press('Enter');
  await held.waiting;
  await button(page, 'People').click();
  await page.getByLabel('Name they').waitFor();
  await held.release();
  check('a late answer leaves the open page marked in the menu', ['true', 'page'].includes(await page.locator('#people').getAttribute('aria-current')));

  await button(page, 'New chat').click();
  await ready(page);
  held = await hold(page, 'POST', '/messages');
  await page.getByLabel('Message', { exact: true }).fill('A first question');
  await page.keyboard.press('Enter');
  await held.waiting;
  await button(page, 'New chat').click();
  await ready(page);
  await page.getByLabel('Message', { exact: true }).fill('A second question');
  await held.release();
  await button(page, 'Your account').click();
  await button(page, 'Sign out other browsers').waitFor();
  await button(page, 'New chat').click();
  await ready(page);
  check('text typed in another new chat is kept', (await page.getByLabel('Message', { exact: true }).inputValue()) === 'A second question');

  // The question arrives, but its answer is lost on the way back.
  const before = sent;
  let lost = false;
  await page.route(home + 'api/messages', async (route) => {
    if (lost) return route.fallback();
    lost = true;
    await route.fetch();
    await route.abort();
  });
  await page.getByLabel('Message', { exact: true }).fill('A second question');
  await page.getByLabel('Message', { exact: true }).press('Enter');
  await page.getByText('isn’t answering').waitFor();
  await page.getByLabel('Message', { exact: true }).press('Enter');
  await page.locator('main').getByText('Hello').waitFor();
  check('a question sent again after a lost answer reaches the provider once', sent === before + 1);
  check('and is in one chat', (await listed('A second question')) === 1);

  // New chat is pressed again, and the question is asked before that chat has opened.
  const box = page.getByLabel('Message', { exact: true }), asked = sent;
  await button(page, 'New chat').click();
  await page.getByRole('heading', { name: 'New chat' }).waitFor();
  await ready(page);
  held = await hold(page, 'GET', '/models');
  await button(page, 'New chat').click();
  await held.waiting;
  await box.fill('A quick question');
  await box.press('Enter');
  await held.release();
  await page.waitForTimeout(1000);
  check('a question asked while a new chat opens stays in view', await page.locator('main').getByText('Hello').isVisible());
  check('and isn’t left in the box', (await box.inputValue()) === '' && sent === asked + 1);

  // A new chat is opened while the question is on its way.
  await button(page, 'New chat').click();
  await page.getByRole('heading', { name: 'New chat' }).waitFor();
  await ready(page);
  held = await hold(page, 'POST', '/messages');
  await box.fill('A question on its way');
  await box.press('Enter');
  await held.waiting;
  await button(page, 'New chat').click();
  await page.waitForTimeout(500);
  check('a new chat doesn’t offer a question that is on its way', (await box.inputValue()) === '');
  await held.release();
  await page.route(home + 'api/messages', async (route) => { await page.waitForTimeout(1000); await route.abort(); }, { times: 1 });
  await box.fill('A question that fails');
  const failing = page.waitForEvent('requestfailed', (request) => request.url() === home + 'api/messages');
  await box.press('Enter');
  await button(page, 'New chat').click();
  await failing;
  // Then the page opens the new chat once more, which can take longer than a fixed wait on a busy Mac.
  for (let tries = 0; tries < 80 && (await box.inputValue()) !== 'A question that fails'; tries++) await page.waitForTimeout(100);
  check('a question that couldn’t be sent comes back', (await box.inputValue()) === 'A question that fails');
  await box.fill('');
  await page.locator('nav .list').getByRole('button', { name: 'A second question', exact: true }).click();
  await page.getByRole('heading', { name: 'A second question' }).waitFor();

  held = await hold(page, 'DELETE', '/chats/*');
  await page.getByLabel('Chat options').click();
  await page.getByRole('button', { name: 'Delete', exact: true }).click();
  await page.getByRole('button', { name: 'Delete for good?', exact: true }).click();
  await held.waiting;
  await page.locator('nav .list').getByRole('button', { name: 'A first question', exact: true }).click();
  await page.getByRole('heading', { name: 'A first question' }).waitFor();
  await held.release();
  check('a slow delete removes the right chat', (await listed('A second question')) === 0 && (await listed('A first question')) === 1);
  check('and leaves the open one in view', await page.getByRole('heading', { name: 'A first question' }).isVisible());

  // A backup is being prepared when its owner signs out.
  await api(owner, 'POST', '/backup/code', { current: passwords.Sam });
  page = await open();
  await enter(page, 'Sam');
  await ready(page);
  let saved = 0;
  page.on('download', () => saved++);
  await button(page, 'Backup').click();
  held = await hold(page, 'POST', '/backup');
  await button(page, 'Download a backup').click();
  await held.waiting;
  await swap(page);
  await held.release();
  check('a backup is not saved after its owner signed out', !saved);

  // The same for a file that is read in Home.
  page = await open();
  await enter(page, 'Sam');
  await ready(page);
  page.on('download', () => saved++);
  await button(page, 'Files and facts').click();
  await page.getByLabel('Choose files').setInputFiles([{ ...text('Boiler.txt'), buffer: Buffer.from('The boiler code is 4417\n') }]);
  await page.getByText('Added Boiler.txt').waitFor();
  await button(page, 'Boiler.txt').click();
  held = await hold(page, 'GET', '/files/*/original');
  await button(page, 'Download').click();
  await held.waiting;
  await button(page, 'Close').click();
  await swap(page);
  await held.release();
  check('a file is not saved after its owner signed out', !saved);

  page = await open();
  await enter(page, 'Sam');
  await ready(page);
  await button(page, 'Files and facts').click();
  await page.getByLabel('Choose files').setInputFiles([{ ...text('List.md'), buffer: Buffer.from('- [ ] pack the lamp\n') }]);
  await page.getByText('Added List.md').waitFor();
  await button(page, 'Digests').click();
  const making = page.locator('form', { hasText: 'Save digest' });
  await making.getByLabel('Name').fill('Packing');
  await making.getByRole('checkbox', { name: /List/ }).check();
  await button(page, 'Save digest').click();
  await button(page, 'Run now').waitFor();
  check('a saved digest leaves an empty form', (await making.getByLabel('Name').inputValue()) === '');
  await making.getByLabel('Name').fill('Half a name');
  await making.getByRole('checkbox', { name: /List/ }).check();
  await button(page, 'Run now').click();
  await page.getByText('pack the lamp').waitFor();
  check('running a digest leaves the half-filled form alone', (await making.getByLabel('Name').inputValue()) === 'Half a name'
    && (await making.getByRole('checkbox', { name: /List/ }).isChecked()));
  await button(page, 'Schedule').click();
  await button(page, 'Save schedule').click();
  await page.getByText(/^Every day at/).waitFor();
  check('a saved schedule closes its form', !(await button(page, 'Save schedule').isVisible()));
  let refreshes = 0;
  await page.route(home + 'api/digests', () => refreshes++);
  await page.waitForTimeout(12000);
  check('a slow refresh is not asked for again', refreshes === 1);

  page = await open();
  await page.route(home + 'api/chats', (route) => route.abort());
  await enter(page, 'Sam');
  await page.getByText('isn’t answering').waitFor({ timeout: 3000 }).catch(() => {});
  check('a failed start says so', await page.getByText('isn’t answering').isVisible());
  await page.unroute(home + 'api/chats');
  await button(page, 'Try again').click({ timeout: 3000 }).catch(() => {});
  await ready(page).catch(() => {});
  check('and can be tried again', (await listed(secret)) === 1);

  // The chosen model is turned off while another one is on.
  await turn('family-small', true);
  page = await open();
  await enter(page, 'Sam');
  await ready(page);
  const picker = page.getByLabel('Model', { exact: true });
  const large = await picker.locator('option', { hasText: 'Large' }).textContent();
  await Promise.all([picker.selectOption({ label: large }), page.waitForTimeout(500)]);
  await turn('family-large', false);
  await button(page, 'New chat').click();
  await page.getByText('is no longer available').waitFor({ timeout: 3000 }).catch(() => {});
  check('a chosen model that was turned off is not replaced', (await picker.inputValue()) === '');
  check('the page says which one is gone', await page.getByText(/Family Large.*no longer available/).isVisible());
  await page.getByLabel('Message', { exact: true }).fill('A made-up question');
  check('nothing can be sent before a new choice', await button(page, 'Send').isDisabled());
  await picker.selectOption({ index: 1 });
  check('a new choice clears the notice', !(await page.getByText('no longer available').isVisible()));
  await button(page, 'Send').click();
  await page.getByText('Hello').waitFor();
  await button(page, 'New chat').click();
  await ready(page);
  check('the new choice is kept', (await picker.inputValue()) !== '' && !(await page.getByText('no longer available').isVisible()));

  check('no script errors', !errors.length);
  if (errors.length) console.log(errors);
  await browser.close();
  fake.close();
  fake.closeAllConnections();
  process.exit(failed ? 1 : 0);
})().catch((error) => {
  console.error(error);
  process.exit(1);
});

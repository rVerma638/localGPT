// Checks the chat list and the conversation screen: names, pins, the archive, search, copying, Markdown,
// unsent text, choices after a failed reply, and that a session's end clears what the tab kept.
//
// It needs an empty localGPT Home with made-up data and Playwright:
//   node Tests/Browser/chat.js '<setup link from the app>'
// Never point it at a home in use: it creates accounts. It sends nothing outside this Mac.
// Set BROWSER=webkit to use WebKit.
const name = process.env.BROWSER || 'chromium';
const { [name]: engine } = require('playwright');
const http = require('http');
const url = process.argv[2];

// A stand-in provider. It fails once when asked to, and never finds the small model.
const md =
  "Here's a **quick plan** for the week.\n\n## Dinners\n\n1. *Monday*: pasta with `basil`\n2. Tuesday: tacos\n   - corn tortillas\n   - black beans\n3. Wednesday: soup\n\n| Day | Cook | Time |\n|---|---|---|\n| Mon | Sam | 30 min |\n| Tue | Kim | 20 min |\n\n```python\nfor day in week:\n    print(day)  # <script>alert(1)</script>\n```\n\n> Shop on Sunday.\n\nSee [a recipe](https://example.com/r) or [bad](javascript:alert(1)). <img src=x onerror=alert(1)>\n\n- [x] shop\n- [ ] cook\n\n~~old~~ snake_case_name \\*literal\\* https://example.com/bare.\n\n| Item | Cost |\n|:--|--:|\n| `a | b` | 1<br>2 |\n| a \\| b | 3 |\n\n````md\n```js\nlet a = 1 // one\n```\n````";
let failed = false;
let asked = 0;

// One line that says how far the checks got. A wait that times out stops the script, and the checks after it don't run.
let last = 'the start';
let version = '';
let checks = 0;
let failures = 0;
let first;
const result = (end) =>
  console.log(`result ${name} ${version}: ${checks} checks, ${failures} failed, ${first ? `first: ${first}, ` : ''}${end}`);

const fake = http.createServer((q, r) => {
  let b = '';
  q.on('data', (d) => (b += d)).on('end', async () => {
    if (q.headers.authorization !== 'Bearer good-key-123456') {
      r.writeHead(401);
      return r.end('{}');
    }
    if (q.url === '/v1/models')
      return r.end(
        JSON.stringify({ data: ['family-large', 'family-small', 'embed-1', 'image-2'].map((id) => ({ id })) }),
      );
    asked++;
    if (JSON.parse(b).model === 'family-small') {
      r.writeHead(404);
      return r.end('{}');
    }
    if (b.includes('please fail once') && !failed) {
      failed = true;
      r.writeHead(429);
      return r.end('{}');
    }
    r.writeHead(200, { 'content-type': 'text/event-stream' });
    const slow = b.includes('slowly');
    const out = b.includes('numbered passages')
      ? 'The boiler code is **4417** [S1]. It was changed in May [S1, S99].'
      : md;
    for (const w of out.match(/[\s\S]{1,12}/g)) {
      r.write('data: ' + JSON.stringify({ choices: [{ delta: { content: w } }] }) + '\n\n');
      await new Promise((f) => setTimeout(f, slow ? 150 : 15));
    }
    r.end('data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n');
  });
});

(async () => {
  // Some waits, such as reading from the page, have no limit of their own.
  setTimeout(() => {
    console.log('FAIL took over 4 minutes, stuck after: ' + last);
    result('stopped after: ' + last);
    process.exit(1);
  }, 240000);
  await new Promise((ready) => fake.listen(0, '127.0.0.1', ready));
  const b = await engine.launch();
  version = b.version();
  const errs = [];
  const c = await b.newContext({
    viewport: { width: 1200, height: 800 },
    // Only Chromium knows these. They let the test read the clipboard back.
    permissions: name === 'chromium' ? ['clipboard-read', 'clipboard-write'] : [],
  });
  // Elsewhere the test notes what the browser accepted.
  await c.addInitScript(() => {
    const write = navigator.clipboard.writeText.bind(navigator.clipboard);
    navigator.clipboard.writeText = async (text) => {
      await write(text);
      window.accepted = text;
    };
  });
  const p = await c.newPage();
  p.setDefaultTimeout(6000);
  p.on('pageerror', (e) => errs.push('PE ' + e));
  p.on('dialog', (d) => {
    errs.push('DIALOG');
    d.dismiss();
  });
  let posts = 0;
  p.on('request', (r) => {
    if (r.url().endsWith('/api/messages')) posts++;
  });
  const ok = (n, v) => {
    console.log(v ? 'ok  ' : 'FAIL', n);
    last = n;
    checks++;
    if (!v) {
      failures++;
      first ??= n;
      process.exitCode = 1;
    }
  };
  const btn = (name, exact = true) => p.getByRole('button', { name, exact });
  const box = () => p.getByLabel('Message', { exact: true });
  const clip = () =>
    p.evaluate((read) => (read ? navigator.clipboard.readText() : (window.accepted ?? '')), name === 'chromium');
  const row = (t) => p.locator('nav .list button', { hasText: t }).first();
  const menu = async (n) => {
    await p.getByLabel('Chat options').click();
    if (n) await p.locator('.options').getByRole('button', { name: n, exact: true }).click();
  };
  const ask = async (t) => {
    await box().fill(t);
    await p.keyboard.press('Enter');
    await p.locator('.message.user', { hasText: t }).last().waitFor();
  };
  const done = () => p.locator('button.main', { hasText: 'Send' }).waitFor();
  const fresh = async () => {
    await btn('New chat').click();
    await p.getByText('What would you like').waitFor();
  };
  await p.goto(url);
  await p.getByLabel('Your name').fill('Sam');
  await p.getByLabel('Password, at least').fill('correct horse battery');
  await p.getByLabel('Password again').fill('correct horse battery');
  await btn('Create account').click();
  await p.locator('select[name=type]').selectOption({ label: 'Another provider' });
  await p.getByLabel('Name', { exact: true }).fill('Home test');
  await p.getByLabel('Web address').fill(`http://127.0.0.1:${fake.address().port}/v1`);
  await p.getByLabel('API key', { exact: true }).fill('good-key-123456');
  await btn('Connect').click();
  for (const m of ['Family Large', 'Family Small']) {
    await p.getByRole('checkbox', { name: m }).check();
    await p.waitForTimeout(300);
  }
  await fresh();
  // Only noted here. Whether it is tall enough is checked with the layout.
  for (const width of [320, 390, 1200]) {
    await p.setViewportSize({ width, height: 800 });
    const { height } = await p.getByLabel('Model', { exact: true }).boundingBox();
    console.log(`note the model menu is ${height} points tall at ${width}`);
  }
  await p.getByLabel('Model', { exact: true }).selectOption({ index: 0 });
  await ask('Plan dinners for the week');
  await p.getByText('Shop on Sunday').waitFor();
  await done();
  await p.waitForTimeout(200);
  ok('model shown in header', (await p.locator('header .title').innerText()).includes('Family Large · Home test'));
  await btn('Copy reply').click();
  await p.getByText('Copied').waitFor();
  ok('copy reply is the raw text', (await clip()).startsWith("Here's a **quick plan**"));
  await btn('Copy code').first().click();
  await p.waitForTimeout(100);
  ok('copy code', (await clip()).startsWith('for day in week:\n    print(day)'));
  const m = p.locator('.message').last();
  ok(
    'markdown',
    await m.evaluate(
      (e) =>
        [...e.querySelectorAll('s')].length === 1 &&
        e.querySelectorAll('.task input:checked').length === 1 &&
        e.querySelectorAll('.task').length === 2 &&
        e.querySelectorAll('td.right').length === 2 &&
        [...e.querySelectorAll('td')].some((t) => t.textContent === 'a | b') &&
        [...e.querySelectorAll('a')].some((a) => a.textContent === 'https://example.com/bare') &&
        e.textContent.includes('snake_case_name') &&
        e.textContent.includes('*literal*') &&
        e.querySelectorAll('td br').length === 1,
    ),
  );
  ok(
    'nested fence kept',
    await m.evaluate((e) =>
      [...e.querySelectorAll('pre')].some((x) => x.textContent === '```js\nlet a = 1 // one\n```'),
    ),
  );
  ok(
    'no html run',
    (await p.locator('main img, main script').count()) === 0 && (await p.locator('a[href^=javascript]').count()) === 0,
  );
  ok('code colored', (await m.locator('.code-word').count()) > 0 && (await m.locator('.code-comment').count()) > 0);
  // rename
  await menu('Rename');
  await p.getByLabel('Chat name').fill('Dinner plan');
  await p.keyboard.press('Enter');
  await row('Dinner plan').waitFor();
  ok('renamed', (await p.locator('header h1').innerText()) === 'Dinner plan');
  await menu('Rename');
  await p.keyboard.press('Escape');
  ok('escape cancels rename', (await p.locator('header h1').innerText()) === 'Dinner plan');
  ok('tab title private', (await p.title()) === 'localGPT Home');
  await fresh();
  await ask('Tell me about the lake');
  await p.getByText('Shop on Sunday').waitFor();
  await done();
  await row('Dinner plan').click();
  await p.locator('header h1', { hasText: 'Dinner plan' }).waitFor();
  await menu('Pin');
  await p.locator('nav h3', { hasText: 'Pinned' }).waitFor();
  ok('pinned first', (await p.locator('nav .list button').first().innerText()) === 'Dinner plan');
  await menu();
  await p.locator('main .scroll').click({ position: { x: 5, y: 5 } });
  ok('menu closes on click away', await p.locator('.options').isHidden());
  await menu();
  await p.evaluate(() => document.activeElement.blur()); // As in Safari, where a click may leave no focus.
  await p.keyboard.press('Escape');
  ok('menu closes with Escape', await p.locator('.options').isHidden());
  // drafts
  await box().fill('Half a thought');
  await row('Tell me about').click();
  await p.locator('header h1', { hasText: 'Tell me' }).waitFor();
  ok('other chat has no draft', (await box().inputValue()) === '');
  await box().fill('Lake draft');
  await fresh();
  await box().fill('New draft');
  await row('Dinner plan').click();
  await p.locator('header h1', { hasText: 'Dinner plan' }).waitFor();
  ok('draft kept', (await box().inputValue()) === 'Half a thought');
  await p.reload();
  await p.locator('header h1', { hasText: 'Dinner plan' }).waitFor();
  ok('reload reopens chat and draft', (await box().inputValue()) === 'Half a thought');
  ok('address stays private', new URL(p.url()).hash === '' && new URL(p.url()).pathname === '/');
  await fresh();
  ok('new chat draft survives reload', (await box().inputValue()) === 'New draft');
  await box().fill('');
  // archive
  await row('Tell me about').click();
  await p.locator('header h1', { hasText: 'Tell me' }).waitFor();
  await box().fill('');
  await menu('Archive');
  await btn('Restore to continue').waitFor();
  ok('archived is read-only', (await box().count()) === 0);
  await row('Dinner plan').click();
  await p.locator('header h1', { hasText: 'Dinner plan' }).waitFor();
  await p.getByText('Archived (1)').waitFor();
  // search
  await p.getByLabel('Search chats').fill('lake');
  await p.locator('.found button').first().waitFor();
  ok('search finds archived', (await p.locator('.found').innerText()).includes('Archived'));
  await p.locator('.found button').first().click();
  await p.locator('.message.match').waitFor();
  ok('match shown', (await p.locator('.message.match').innerText()).includes('lake'));
  await p.getByLabel('Search chats').fill('zebra');
  await p.getByText('No chats have these words').waitFor();
  await p.keyboard.press('Escape');
  ok('escape clears search', (await p.locator('.found').isHidden()) && (await row('Dinner plan').isVisible()));
  await btn('Restore to continue').click();
  await box().waitFor();
  ok('restored', (await p.getByText('Archived (').count()) === 0);
  // failure and retry
  await box().fill('');
  await ask('please fail once');
  await btn('Send again').waitFor();
  const before = posts;
  await p.reload();
  await btn('Send again').waitFor();
  await p.waitForTimeout(500);
  ok('nothing resent by itself', posts === before);
  await btn('Edit question').click();
  ok('edit copies', (await box().inputValue()) === 'please fail once' && posts === before);
  await box().fill('An unsent note');
  await btn('Edit question').click();
  await p.getByText('Send or clear what').waitFor();
  ok('unsent text not replaced', (await box().inputValue()) === 'An unsent note');
  await btn('Send again').click();
  await p.waitForTimeout(100);
  await p.getByText('Shop on Sunday').nth(1).waitFor();
  await done();
  ok('send again sends once', posts === before + 1);
  ok('unsent text stays', (await box().inputValue()) === 'An unsent note');
  ok('retry gone', (await btn('Send again').count()) === 0);
  await box().fill('');
  // The server gets a question but its answer is lost. The same press again doesn't send it twice.
  const lose = async (route) => {
    await route.fetch();
    await route.abort();
  };
  const enter = async () => {
    await p.keyboard.press('Enter');
    await p.getByText('isn’t answering').waitFor();
  };
  await p.route('**/api/messages', lose);
  let sent = asked;
  await box().fill('slowly, with a lost answer');
  await enter();
  ok('a question whose answer was lost stays in the box', (await box().inputValue()) === 'slowly, with a lost answer');
  await p.unroute('**/api/messages', lose);
  await p.keyboard.press('Enter');
  await btn('Stop').waitFor();
  ok('pressing Send once more sends it only once', asked === sent + 1);
  await btn('Stop').click();
  await btn('Send again').waitFor();
  await p.route('**/api/messages', lose);
  await btn('Send again').click();
  await p.getByText('isn’t answering').waitFor();
  await p.unroute('**/api/messages', lose);
  await btn('Send again').click();
  await btn('Stop').waitFor();
  ok('Send again is sent only once too', asked === sent + 2);
  await btn('Stop').click();
  await btn('Send again').waitFor();
  // Once the chat has been opened again, its outcome is known, so Send again is a new message.
  await p.route('**/api/messages', lose);
  await btn('Send again').click();
  await p.getByText('isn’t answering').waitFor();
  await p.unroute('**/api/messages', lose);
  await row('Dinner plan').click();
  await p.locator('header h1', { hasText: 'Dinner plan' }).waitFor();
  await row('Tell me about').click();
  await btn('Stop').click();
  await btn('Send again').waitFor();
  sent = asked;
  await btn('Send again').click();
  await btn('Stop').waitFor();
  await p.waitForTimeout(300);
  ok('Send again after seeing the outcome does send', asked === sent + 1);
  await btn('Stop').click();
  await btn('Send again').waitFor();
  // The same when the reply finished normally.
  await p.route('**/api/messages', lose);
  await box().fill('Asked twice on purpose');
  await enter();
  await p.unroute('**/api/messages', lose);
  await row('Dinner plan').click();
  await p.locator('header h1', { hasText: 'Dinner plan' }).waitFor();
  await row('Tell me about').click();
  await p.locator('.message.user', { hasText: 'Asked twice' }).waitFor();
  await btn('Send').waitFor();
  sent = asked;
  await box().fill('Asked twice on purpose');
  await p.keyboard.press('Enter');
  await p.locator('.message.user', { hasText: 'Asked twice' }).nth(1).waitFor();
  await p.waitForTimeout(300);
  ok('asking the same again after its reply does send', asked === sent + 1);
  await done();
  // A reload while a question is on its way keeps its text.
  const stall = () => {};
  await p.route('**/api/messages', stall);
  await box().fill('Caught by a reload');
  await p.keyboard.press('Enter');
  await p.waitForTimeout(200);
  await p.reload();
  await p.unroute('**/api/messages', stall);
  await p.locator('header h1', { hasText: 'Tell me' }).waitFor();
  ok('a reload while sending keeps the text', (await box().inputValue()) === 'Caught by a reload');
  await box().fill('');
  await ask('now slowly please');
  await btn('Stop').waitFor();
  await p.waitForTimeout(500);
  await menu('Pin');
  await p.waitForTimeout(300);
  ok('pin during a reply keeps it going', (await btn('Stop').count()) === 1);
  await btn('Stop').click();
  await btn('Ask in a new chat').waitFor();
  await btn('Ask in a new chat').click();
  await p.getByText('What would you like').waitFor();
  ok('new chat has the question', (await box().inputValue()) === 'now slowly please');
  await box().fill('');
  await p.getByLabel('Model', { exact: true }).selectOption({ index: 1 });
  await ask('Try the small one');
  await btn('New chat with another model').waitFor();
  ok('missing model offers no resend', (await btn('Send again').count()) === 0);
  // A change that finishes after someone has moved on leaves the page they are on marked in the menu.
  await row('Dinner plan').click();
  await p.locator('header h1', { hasText: 'Dinner plan' }).waitFor();
  const later = async (method, act) => {
    let release;
    const held = new Promise((next) => (release = next));
    const hold = async (route) => {
      if (route.request().method() !== method) return route.fallback();
      await held;
      await route.continue();
    };
    await p.route('**/api/chats/*', hold);
    const [answer] = await Promise.all([
      p.waitForResponse((r) => r.request().method() === method && r.url().includes('/api/chats/')),
      (async () => {
        await act();
        await btn('People').click();
        await p.getByLabel('Name they').waitFor();
        release();
      })(),
    ]);
    // Chromium on a Mac may never report the end of a held request, so this doesn't wait for it.
    ok(`the late ${method} was accepted`, answer.ok());
    await p.waitForTimeout(500);
    await p.unroute('**/api/chats/*', hold);
    return p.locator('#people[aria-current=page]').count();
  };
  ok('a late pin keeps the page marked', (await later('PATCH', () => menu('Unpin'))) === 1);
  await fresh();
  await p.getByLabel('Model', { exact: true }).selectOption({ label: 'Family Large · Home test' });
  await ask('Something to throw away');
  await done();
  const thrown = later('DELETE', async () => {
    await menu();
    await btn('Delete').click();
    await btn('Delete for good?').click();
  });
  ok('a late delete keeps the page marked', (await thrown) === 1);
  const kept = await p.evaluate(async () => {
    const headers = { Authorization: 'Bearer ' + localStorage.getItem('session') };
    return (await (await fetch('/api/chats', { headers })).json()).map((chat) => chat.title);
  });
  ok('leaving the page doesn’t cancel the delete', !kept.includes('Something to throw away') && kept.length > 1);
  ok(
    'and removes the right chat',
    (await row('Something to throw').count()) === 0 && (await row('Dinner plan').count()) === 1,
  );
  await row('Try the small').click();
  await p.locator('header h1', { hasText: 'Try the small' }).waitFor();
  // delete
  await menu();
  await btn('Delete').click();
  await btn('Delete for good?').click();
  await p.getByText('What would you like').waitFor();
  ok('deleted', (await row('Try the small').count()) === 0);
  // phone, dark
  await row('Dinner plan').click();
  await p.setViewportSize({ width: 390, height: 780 });
  await p.emulateMedia({ colorScheme: 'dark' });
  await p.waitForTimeout(300);
  ok('phone shows model', await p.getByText('Family Large · Home test').isVisible());
  ok('no overflow', await p.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
  await btn('Menu').click();
  await p.setViewportSize({ width: 1200, height: 800 });
  // session end
  await row('Dinner plan').click();
  await box().fill('secret draft');
  ok('draft stored', (await p.evaluate(() => JSON.stringify(sessionStorage))).includes('secret draft'));
  await p.evaluate(async () => {
    await fetch('/api/session', {
      method: 'DELETE',
      headers: { Authorization: 'Bearer ' + localStorage.getItem('session') },
    });
  });
  // The page can notice the ended session by itself first, when it looks again or the window gets focus, and the row
  // is gone then. Either way it has to end up at Sign in with the drafts cleared.
  await row('Tell me about').click({ timeout: 3000 }).catch(() => {});
  await p.getByRole('heading', { name: 'Sign in' }).waitFor();
  ok('ended session clears drafts', (await p.evaluate(() => sessionStorage.length)) === 0);
  await p.getByLabel('Name').fill('Sam');
  await p.getByLabel('Password').fill('correct horse battery');
  await btn('Sign in').click();
  await row('Dinner plan').click();
  await p.locator('header h1', { hasText: 'Dinner plan' }).waitFor();
  ok('draft gone after sign-in', (await box().inputValue()) === '');
  await box().fill('another');
  await btn('Sign out Sam').click();
  await p.getByRole('heading', { name: 'Sign in' }).waitFor();
  ok('sign-out clears drafts', (await p.evaluate(() => sessionStorage.length)) === 0);
  console.log('errors', errs);
  if (errs.length) process.exitCode = 1;
  result(`${errs.length} page errors, reached the end`);
  await b.close();
  process.exit();
})().catch((e) => {
  console.error(e);
  result('stopped after: ' + last);
  process.exit(1);
});

// Checks the page after someone's access or role changes, and every button that asks twice.
//
// It needs an empty localGPT Home with made-up data and Playwright:
//   node Tests/Browser/access.js '<setup link from the app>'
// Never point it at a home in use: it creates accounts. It sends nothing outside this Mac.
const engine = require('playwright')[process.env.BROWSER || 'chromium'];
const http = require('http');
const url = process.argv[2],
  home = new URL('/', url).href;

// A stand-in provider. It takes its time when asked to answer slowly.
const fake = http.createServer((request, response) => {
  let body = '';
  request
    .on('data', (part) => {
      body += part;
    })
    .on('end', async () => {
      if (request.url === '/v1/models') return response.end('{"data":[{"id":"family-large"}]}');
      response.writeHead(200, { 'content-type': 'text/event-stream' });
      for (let word = 0; word < (body.includes('slowly') ? 40 : 2) && !response.destroyed; word++) {
        response.write('data: {"choices":[{"delta":{"content":"word "}}]}\n\n');
        await new Promise((next) => setTimeout(next, 100));
      }
      response.end('data: {"choices":[{"delta":{},"finish_reason":"stop"}]}\n\ndata: [DONE]\n\n');
    });
});

(async () => {
  await new Promise((ready) => fake.listen(0, '127.0.0.1', ready));
  const provider = `http://127.0.0.1:${fake.address().port}/v1`;
  const browser = await engine.launch();
  const errs = [],
    pw = 'correct horse battery';
  // Pressing a button in Safari takes focus from whatever had it, the button itself included, and gives it to nothing.
  const safari = () =>
    addEventListener('mousedown', (e) => {
      if (e.target.closest('button')) {
        e.preventDefault();
        document.activeElement?.blur();
      }
    });
  const ctx = async () => {
    const c = await browser.newContext({ viewport: { width: 1200, height: 850 } });
    await c.addInitScript(safari);
    const p = await c.newPage();
    p.setDefaultTimeout(5000);
    p.on('pageerror', (e) => errs.push('PE ' + e));
    return p;
  };
  const btn = (q, n) => q.getByRole('button', { name: n, exact: true });
  const say = (n, ok) => {
    console.log(ok ? 'ok  ' : 'FAIL', n);
    if (!ok) process.exitCode = 1;
  };
  const seen = (l) =>
    l.waitFor({ timeout: 2500 }).then(
      () => true,
      () => false,
    );
  const p = await ctx();
  await p.goto(url);
  await p.getByLabel('Your name').fill('Sam');
  await p.getByLabel('Password, at least').fill(pw);
  await p.getByLabel('Password again').fill(pw);
  await btn(p, 'Create account').click();
  await p.locator('select[name=type]').selectOption({ label: 'Other (OpenAI-compatible)' });
  await p.getByLabel('Name', { exact: true }).fill('Home test');
  await p.getByLabel('Web address').fill(provider);
  await p.getByLabel('API key', { exact: true }).fill('good-key-123456');
  await btn(p, 'Test and save').click();
  await p.getByRole('checkbox', { name: 'family-large' }).check();
  await p.getByText('1 of 1 models on').waitFor();
  await btn(p, 'People').click();
  await p.getByLabel('Name they').fill('Kim');
  await btn(p, 'Create invitation').click();
  const link = await p.getByLabel('Invitation for Kim').inputValue();
  const k = await ctx();
  await k.goto(link);
  await k.getByLabel('Password, at least').fill('a family password');
  await k.getByLabel('Password again').fill('a family password');
  await btn(k, 'Join').click();
  await k.getByText('What would you like').waitFor();
  await k.getByLabel('Message').fill('Kims own secret');
  await k.keyboard.press('Enter');
  await k.getByRole('button', { name: 'Delete', exact: true }).waitFor();
  await k.waitForTimeout(1500);
  // Click away and Tab away both take the question back.
  await btn(p, 'People').click();
  const off = btn(p, 'Turn off access'),
    sure = btn(p, 'Sign out and turn off?');
  await off.click();
  await sure.waitFor();
  await p.getByLabel('Name they').click();
  say('click away resets', await seen(off));
  await off.click();
  await sure.waitFor();
  await p.keyboard.press('Tab');
  say('Tab away resets', await seen(off));
  await off.click();
  await sure.waitFor();
  await p.getByRole('heading', { name: 'Invite someone' }).click();
  say('click on plain text resets', await seen(off));
  await off.focus();
  await p.keyboard.press('Enter');
  await p.keyboard.press('Escape');
  say('Escape resets', await seen(off));
  // Idle member: the first click after losing access is Your account.
  await off.click();
  await sure.click().catch(() => {});
  say('second click turns access off', await seen(p.getByText('Access turned off')));
  if (await off.count()) {
    await off.focus();
    await p.keyboard.press('Enter');
    await p.keyboard.press('Enter');
    await p.getByText('Access turned off').waitFor();
  }
  await btn(k, 'Your account').click();
  say('first click on Your account asks to sign in', await seen(k.getByRole('heading', { name: 'Sign in' })));
  say('nothing private left', !(await k.locator('body').innerText()).includes('Kims own'));
  // Active reply: the page signs out by itself.
  await btn(p, 'Turn on access').click();
  await off.waitFor();
  await k.goto(home);
  await k.getByLabel('Name').fill('Kim');
  await k.getByLabel('Password').fill('a family password');
  await btn(k, 'Sign in').click();
  await k.getByLabel('Message').fill('Now slowly please');
  await k.keyboard.press('Enter');
  await btn(k, 'Stop').waitFor();
  await k.waitForTimeout(900);
  await off.focus();
  await p.keyboard.press('Enter');
  await p.keyboard.press('Enter');
  await p.getByText('Access turned off').waitFor();
  say('during a reply it signs out by itself', await seen(k.getByRole('heading', { name: 'Sign in' })));
  // The other two confirmations.
  await btn(p, 'Providers and models').click();
  await btn(p, 'Remove').click();
  await btn(p, 'Remove it and its key?')
    .click()
    .catch(() => {});
  say(
    'second click removes the provider',
    await btn(p, 'Remove')
      .waitFor({ state: 'detached', timeout: 3000 })
      .then(
        () => true,
        () => false,
      ),
  );
  await k.goto(home);
  await btn(p, 'People').click();
  await btn(p, 'Turn on access').click();
  await off.waitFor();
  await k.getByLabel('Name').fill('Kim');
  await k.getByLabel('Password').fill('a family password');
  await btn(k, 'Sign in').click();
  await btn(k, 'New chat').waitFor();
  const live = (l) =>
    l.waitFor({ timeout: 12500 }).then(
      () => true,
      () => false,
    );
  say('a member has no People page', !(await btn(k, 'People').isVisible()));
  await btn(p, 'Make admin').click();
  say('a new admin gets People without a reload', await live(btn(k, 'People')));
  await btn(k, 'People').click();
  await k.getByText('Kim (you)').waitFor();
  await btn(p, 'Make member').click();
  say(
    'a former admin leaves People without a reload',
    (await live(k.getByRole('heading', { name: 'New chat' }))) && !(await btn(k, 'People').isVisible()),
  );
  await btn(p, 'Make admin').click();
  await live(btn(k, 'People'));
  await btn(k, 'People').click();
  await k.getByLabel('Name they').fill('Robin');
  await btn(k, 'Create invitation').click();
  say('another admin sees a new person without a reload', await live(p.getByRole('heading', { name: 'Robin' })));
  say('the one-time link stays on the page', (await k.getByLabel('Invitation for Robin').count()) === 1);
  await btn(p, 'New chat').click();
  await btn(p, 'People').click();
  await off.click();
  await sure.click();
  say('an idle page signs out by itself', await live(k.getByRole('heading', { name: 'Sign in' })));
  await btn(p, 'People').click();
  await p.getByLabel('Name they').waitFor();
  await p.keyboard.press('Alt+KeyN');
  say('Option N opens a new chat when nothing has focus', await seen(p.locator('#people[aria-current=false]')));
  say('no script errors', !errs.length);
  await browser.close();
  fake.close();
  fake.closeAllConnections();
})().catch((error) => {
  console.error(error);
  process.exit(1);
});

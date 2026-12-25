// The page itself: its policy, the bridge to the app, names and touch sizes.
const { test, expect, open, at, demo } = require('./helpers');

test('the page allows only its own files and Spotify pictures, and no zoom or selection', async ({ page }) => {
  await open(page);
  const policy = await page.locator('meta[http-equiv="Content-Security-Policy"]').getAttribute('content');
  const rules = Object.fromEntries(policy.split(';').map((r) => r.trim().split(' ')).map(([name, ...values]) => [name, values.join(' ')]));
  expect(rules['default-src']).toBe("'none'");
  expect(rules['script-src']).toBe("'self'");
  expect(rules['font-src']).toBe("'self'");
  expect(rules['img-src']).toBe("'self' data: blob: https://i.scdn.co https://image-cdn-ak.spotifycdn.com https://image-cdn-fa.spotifycdn.com https://mosaic.scdn.co");
  const viewport = await page.locator('meta[name="viewport"]').getAttribute('content');
  expect(viewport).toContain('viewport-fit=cover');
  expect(viewport).toContain('user-scalable=no');
  expect(await page.evaluate(() => getComputedStyle(document.body).webkitUserSelect)).toBe('none');
  await expect.poll(() => page.evaluate(() => document.fonts.check('700 20px "Barlow Condensed"'))).toBe(true);
});

test("in the app, requests go to the native side with the key", async ({ page }) => {
  await open(page, {}, () => {
    window.__sent = [];
    window.__radioKey = 'key-1';
    window.webkit = { messageHandlers: { radio: { postMessage: (m) => { window.__sent.push(m); return window.RadioDemo.request(m.method, m.path); } } } };
  });
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
  const sent = await page.evaluate(() => window.__sent);
  expect(sent[0]).toEqual({ key: 'key-1', method: 'GET', path: expect.any(String) });
  expect(sent.every((m) => m.key === 'key-1')).toBe(true);
});

test('a refused request throws with the code and limit of the answer; a slow one with "timeout"', async ({ page }) => {
  await open(page);
  const thrown = await page.evaluate(async () => {
    const { api } = await import('/host.js');
    window.demo.respond('/x', { status: 429, body: { error: 'Slow down', code: 'limited', limit: { kind: 'rate', until: 5 } } });
    window.demo.respond('/y', { delay: 1000 });
    const read = (e) => ({ message: e.message, status: e.status, code: e.code, limit: e.limit });
    return [await api('/x').catch(read), await api('/y', 'GET', 50).catch(read)];
  });
  expect(thrown[0]).toEqual({ message: 'Slow down', status: 429, code: 'limited', limit: { kind: 'rate', until: 5 } });
  expect(thrown[1].code).toBe('timeout');
});

test('without a logo file of your own the default logo is shown', async ({ page }) => {
  await page.route('**/radio/logo.png', (route) => route.fulfill({ status: 404 }));
  await open(page);
  const logo = at(page, '.sr-head img.sr-logo');
  await expect(logo).toHaveAttribute('src', 'radio/logo-default.svg');
  await expect.poll(() => logo.evaluate((img) => img.naturalWidth)).toBeGreaterThan(0);
});

const controls = (page) => page.evaluate(() => [...document.querySelectorAll('#radio button, #radio input')]
  .filter((e) => e.checkVisibility({ visibilityProperty: true, opacityProperty: true }))
  .map((e) => {
    const r = e.getBoundingClientRect();
    return { cls: e.className, name: (e.getAttribute('aria-label') || e.textContent).trim(), w: e.offsetWidth, h: e.offsetHeight, x: r.x };
  }));
const check = (found) => {
  expect(found.length).toBeGreaterThan(0);
  expect(found.filter((c) => !c.name)).toEqual([]);
  expect(found.filter((c) => c.w < 40 || c.h < 40)).toEqual([]);
};

test('every control has a name and is at least 40 px', async ({ page }) => {
  await open(page);
  await expect(at(page, '.sr-np')).toBeVisible();
  check(await controls(page));
  await at(page, '.sr-mode[data-mode="vehicle"]').click();
  await page.waitForTimeout(700);
  check(await controls(page));
  await at(page, '.sr-np').click();
  await expect(at(page, '.sr-row.current')).toBeVisible();
  await page.waitForTimeout(700);
  check(await controls(page));
  await at(page, '.sr-devbtn').click();
  await expect(at(page, '.sr-devrows .sr-dev')).toHaveCount(3);
  check(await controls(page));
});

test('connect and pair are named and large enough', async ({ page }) => {
  await open(page, { auth: 'none', mac: 'none' });
  await expect(at(page, '.sr-connectbtn')).toBeVisible();
  check(await controls(page));
  await at(page, '.sr-mode[data-mode="vehicle"]').click();
  await expect(at(page, '.sr-pair')).toBeVisible();
  await page.waitForTimeout(700);
  check(await controls(page));
});

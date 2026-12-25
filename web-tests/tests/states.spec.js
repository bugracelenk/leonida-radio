// The connect, expired, offline, limit and Mac messages.
const { test, expect, open, at, demo, asked, count, nowName, PAGE } = require('./helpers');

const connect = (page) => page.getByRole('button', { name: 'Connect Spotify' });
const vehicle = (page) => at(page, '.sr-mode[data-mode="vehicle"]').click();

test('first start shows CONNECT SPOTIFY, Vehicle can still be opened, and connecting brings the stations', async ({ page }) => {
  await open(page, { auth: 'none' });
  await expect(connect(page)).toBeVisible();
  await expect(at(page, '.sr-expired')).toBeHidden();
  await expect(at(page, '.sr-carousel')).toBeHidden();
  await expect(at(page, '.sr-tune')).toBeDisabled();
  await expect(at(page, '.sr-np')).toBeHidden();
  await vehicle(page);
  await expect(at(page, '.sr-claude .sr-stat')).toHaveCount(3);
  await expect(connect(page)).toBeHidden();
  await at(page, '.sr-mode[data-mode="radio"]').click();
  await connect(page).click();
  await expect(at(page, '.sr-name')).not.toBeEmpty();
  await expect(connect(page)).toBeHidden();
  expect(await asked(page, '/session/connect')).toEqual(['POST /session/connect']);
});

test('an expired sign-in says so, also when it runs out while tuned in', async ({ page }) => {
  await open(page, { radio: 'tuned' });
  await expect(at(page, '.sr-row.current')).toBeVisible();
  await demo(page, () => window.demo.setAuth('expired'));
  await expect(connect(page)).toBeVisible({ timeout: 15_000 });
  await expect(at(page, '.sr-expired')).toBeVisible();
  await expect(at(page, '.sr-expired')).toHaveText('Your Spotify sign-in has expired');
  await expect(page.locator(PAGE)).not.toHaveClass(/sr-tuned/);
});

test('a sign-in sheet closed or refused leaves CONNECT SPOTIFY', async ({ page }) => {
  await open(page, { auth: 'expired' }, () => window.demo.setConnectAnswer({ ok: false, cancelled: true }));
  await expect(at(page, '.sr-expired')).toBeVisible();
  await connect(page).click();
  await expect(connect(page)).toBeEnabled();
  await expect(page.locator('#toast')).toBeEmpty();
  await demo(page, () => window.demo.setConnectAnswer({ ok: false, error: 'Spotify said no' }));
  await connect(page).click();
  await expect(page.locator('#toast')).toHaveText('Spotify said no');
  await expect(connect(page)).toBeVisible();
});

test('without internet the last picture stays, the controls dim and one line says so', async ({ page }) => {
  await open(page, { radio: 'tuned', device: 'phone', mac: 'none' });
  await expect(at(page, '.sr-row.current')).toBeVisible();
  const song = await nowName(page).textContent();
  await demo(page, () => window.demo.respond('/controls/spotify/state', { status: 503, body: { error: 'offline', code: 'offline' } }));
  await expect(at(page, '.sr-line')).toHaveText('No internet connection');
  await expect(page.locator('body')).toHaveClass(/offline/);
  await expect(nowName(page)).toHaveText(song);
  await expect(at(page, '.sr-row')).not.toHaveCount(0);
  expect(Number(await at(page, '.sr-player .sr-play').evaluate((e) => getComputedStyle(e).opacity))).toBeLessThan(1);
  await demo(page, () => window.demo.clearRules());
  await expect(at(page, '.sr-line')).toBeHidden();
  await expect(page.locator('body')).not.toHaveClass(/offline/);
});

test('a limit shows a line only once it has lasted 30 s', async ({ page }) => {
  await page.clock.install();
  await open(page, { radio: 'tuned' }, () => window.demo.setLimit({ kind: 'rate', until: Date.now() + 120_000 }));
  await expect(at(page, '.sr-row.current')).toBeVisible();
  await page.clock.runFor(20_000);
  await expect(at(page, '.sr-line')).toBeHidden();
  await page.clock.runFor(12_000);
  await expect(at(page, '.sr-line')).toHaveText('Spotify is limiting requests');
  await demo(page, () => window.demo.setLimit(null));
  await page.clock.fastForward('02:00');
  await page.clock.runFor(2000);
  await expect(at(page, '.sr-line')).toBeHidden();
});

test('Vehicle with a Mac never paired offers PAIR THE MAC', async ({ page }) => {
  await open(page, { mac: 'none' });
  await vehicle(page);
  const pair = page.getByRole('button', { name: 'Pair the Mac', exact: true });
  await expect(pair).toBeVisible();
  await expect(at(page, '.sr-cols')).toBeHidden();
  await pair.click();
  await expect(at(page, '.sr-mac .sr-col-title')).toHaveText('DESK-PC');
  await expect(pair).toBeHidden();
  expect(await asked(page, '/session/pair')).toEqual(['POST /session/pair']);
});

test('a scanner closed without pairing changes nothing', async ({ page }) => {
  await open(page, { mac: 'none' }, () => window.demo.setPairAnswer({ ok: false, cancelled: true }));
  await vehicle(page);
  const pair = page.getByRole('button', { name: 'Pair the Mac', exact: true });
  await pair.click();
  await expect(pair).toBeEnabled();
  await expect(at(page, '.sr-cols')).toBeHidden();
});

test('a Mac that does not answer says MAC NOT REACHABLE and recovers by itself', async ({ page }) => {
  await page.clock.install();
  await open(page, { mac: 'offline' });
  await vehicle(page);
  await expect(at(page, '.sr-macline')).toHaveText('Mac not reachable');
  await expect(at(page, '.sr-macline button')).toBeHidden();
  await expect(at(page, '.sr-cols')).toBeHidden();
  await demo(page, () => window.demo.setMac('ok'));
  await page.clock.runFor(11_000);
  await expect(at(page, '.sr-mac .sr-col-title')).toHaveText('DESK-PC');
  await expect(at(page, '.sr-macline')).toBeHidden();
});

test('a changed key offers PAIR THE MAC AGAIN', async ({ page }) => {
  await open(page);
  await vehicle(page);
  await expect(at(page, '.sr-mac .sr-col-title')).toHaveText('DESK-PC');
  await demo(page, () => window.demo.setMac('refused'));
  await expect(page.getByRole('button', { name: 'Pair the Mac again' })).toBeVisible();
  await expect(at(page, '.sr-cols')).toBeHidden();
  await page.waitForTimeout(600);
  await demo(page, () => window.demo.clearLog());
  await page.waitForTimeout(2500);
  expect(await count(page, '/state')).toBe(0);
  expect(await count(page, '/media')).toBe(0);
});

test('Claude numbers the Mac does not have yet are asked for again soon; none at all says what to do', async ({ page }) => {
  await open(page);
  await demo(page, () => window.demo.setQuotas({ overview: null, providers: [
    { id: 'claude', name: 'Claude', plan: 'Claude', limits: [], updatedAt: null, error: 'Checking Claude usage' }] }));
  await vehicle(page);
  await expect(at(page, '.sr-claude')).toContainText('Checking Claude usage');
  await demo(page, () => window.demo.setQuotas(null));
  await expect(at(page, '.sr-claude')).toContainText('5-hour session', { timeout: 8000 });
  await expect(at(page, '.sr-claude')).not.toContainText('Checking');
});

test('a Mac without a Claude Code sign-in says so', async ({ page }) => {
  await open(page);
  await demo(page, () => window.demo.setQuotas({ overview: null, providers: [] }));
  await vehicle(page);
  await expect(at(page, '.sr-claude')).toContainText('Sign in to Claude Code on the Mac');
});

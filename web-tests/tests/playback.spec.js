const { test, expect, open, at, demo, spotify, asked, count, posts, clearLog, playIcon, setHidden, PAGE } = require('./helpers');

const elapsed = (page) => at(page, '.sr-player .sr-elapsed');
const tuned = async (page, options, before) => {
  await open(page, { radio: 'tuned', ...options }, before);
  await expect(at(page, '.sr-row.current')).toBeVisible();
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'pause');
};

test('the same song moves from the Mac to the iPad: pause is offered and sent, and the position follows the iPad', async ({ page }) => {
  await tuned(page);
  await at(page, '.sr-devbtn').click();
  await at(page, '.sr-dev[data-id="ipad"]').click();
  await expect(at(page, '.sr-dev[data-id="ipad"]')).toHaveAttribute('aria-current', 'true');
  await page.keyboard.press('Escape');
  expect((await demo(page, () => window.demo.media())).playing).toBe(false);
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'pause');
  await demo(page, () => window.demo.seek(100_000));
  await expect(elapsed(page)).toHaveText(/^1:(3|4)\d$/, { timeout: 5000 });
  await clearLog(page);
  await at(page, '.sr-player .sr-play').click();
  await expect.poll(() => posts(page)).toEqual(['POST /controls/spotify/action/pause']);
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'play');
  // paused on the iPad, it is still the iPad that counts, not where the Mac was left
  await page.waitForTimeout(4000);
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'play');
  await expect(elapsed(page)).toHaveText(/^1:(3|4)\d$/);
  await at(page, '.sr-player .sr-play').click();
  await expect.poll(() => posts(page)).toEqual(['POST /controls/spotify/action/pause', 'POST /controls/spotify/action/play']);
});

test('a move made outside the app is noticed after the Mac has been paused for 6 s while Spotify plays', async ({ page }) => {
  await tuned(page);
  await demo(page, () => window.demo.moveTo('phone'));
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'play');
  await page.waitForTimeout(3000);
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'play');
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'pause', { timeout: 8000 });
  await demo(page, () => window.demo.seek(100_000));
  await expect(elapsed(page)).toHaveText(/^1:(3|4|5)\d$/, { timeout: 5000 });
});

test('opened while the Mac is paused and the music plays elsewhere: at once what plays', async ({ page }) => {
  await open(page, { radio: 'tuned' }, () => window.demo.moveTo('phone'));
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'pause', { timeout: 3000 });
});

test('the Mac playing again is what counts again', async ({ page }) => {
  await tuned(page);
  await demo(page, () => window.demo.moveTo('phone'));
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'play');
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'pause', { timeout: 10_000 });
  await demo(page, () => window.demo.moveTo('mac'));
  await demo(page, () => window.demo.macNext());
  const name = (await spotify(page)).current.name;
  await expect(at(page, '.sr-player .sr-now-name')).toHaveText(name, { timeout: 3000 });
});

test("a pause tapped while the Mac plays is not taken for 'elsewhere' when Spotify answers late", async ({ page }) => {
  await tuned(page);
  await demo(page, () => window.demo.hold()); // Spotify goes on saying "playing"
  await at(page, '.sr-player .sr-play').click();
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'play');
  await page.evaluate(() => {
    window.__icons = [];
    const icon = document.querySelector('.sr-player .sr-play .sr-ico');
    new MutationObserver(() => window.__icons.push(icon.dataset.icon)).observe(icon, { attributes: true });
    // caught up after 5 s, but the answers from then on are slow to arrive: the last one in hand still says "playing"
    setTimeout(() => { window.demo.release(); window.demo.respond('/controls/spotify/state', { delay: 3000 }); }, 5000);
  });
  await page.waitForTimeout(9000);
  expect(await page.evaluate(() => window.__icons.filter((i) => i === 'pause'))).toEqual([]);
});

test('how often Spotify is asked', async ({ page }) => {
  await open(page);
  const values = await page.evaluate(async () => {
    const { spotifyEvery } = await import('/radio/schedule.js');
    const base = { playing: true, macReports: false, limit: null, now: 1_000_000 };
    const rate = { kind: 'rate', until: 1_000_000, seen: 970_000 };
    const quota = { kind: 'quota', until: 1_000_500, seen: 1_000_000 };
    return {
      playing: spotifyEvery(base),
      paused: spotifyEvery({ ...base, playing: false }),
      mac: spotifyEvery({ ...base, macReports: true }),
      beforeUntil: spotifyEvery({ ...base, limit: rate, now: 999_999 }),
      atUntil: spotifyEvery({ ...base, limit: rate }),
      lastOfTen: spotifyEvery({ ...base, limit: rate, now: 1_599_999 }),
      after: spotifyEvery({ ...base, limit: rate, now: 1_600_000 }),
      limitedPaused: spotifyEvery({ ...base, playing: false, limit: rate }),
      quota: spotifyEvery({ ...base, limit: quota }),
      quotaLast: spotifyEvery({ ...base, limit: quota, now: 1_599_999 }),
      quotaAfter: spotifyEvery({ ...base, limit: quota, now: 1_600_000 }),
    };
  });
  expect(values).toEqual({ playing: 2000, paused: 10000, mac: 10000, beforeUntil: null, atUntil: 5000, lastOfTen: 5000, after: 2000, limitedPaused: 10000,
    quota: null, quotaLast: null, quotaAfter: 2000 });
});

const STATE = '/controls/spotify/state';
// the timed reads only: a control, a song's end or a change on the Mac also reads, with ?fresh=1
const timed = async (page) => (await asked(page, STATE)).filter((x) => !x.includes('?fresh')).length;

test('playing elsewhere, Spotify is asked about every 2 s', async ({ page }) => {
  await tuned(page, { device: 'phone', mac: 'none' });
  await clearLog(page);
  await page.waitForTimeout(6200);
  const n = await timed(page);
  expect(n).toBeGreaterThanOrEqual(2);
  expect(n).toBeLessThanOrEqual(4);
});

test('a rate limit stops the reads until it ends, then they come every 5 s; a tap still reads', async ({ page }) => {
  await page.clock.install();
  await tuned(page, { device: 'phone', mac: 'none' });
  await demo(page, () => window.demo.setLimit({ kind: 'rate', until: Date.now() + 20_000 }));
  await page.clock.runFor(2500);
  await clearLog(page);
  await page.clock.runFor(10_000);
  expect(await timed(page)).toBe(0);
  await at(page, '.sr-player .sr-play').click();
  await expect.poll(() => count(page, STATE + '?fresh=1')).toBeGreaterThan(0);
  await demo(page, () => window.demo.setLimit(null));
  await page.clock.runFor(1000);
  await at(page, '.sr-player .sr-play').click(); // plays again: paused, it would be every 10 s
  await page.clock.runFor(10_000);
  await clearLog(page);
  await page.clock.runFor(20_000);
  const n = await timed(page);
  expect(n).toBeGreaterThanOrEqual(3);
  expect(n).toBeLessThanOrEqual(5);
});

test('a quota refusal stops regular reads for 10 minutes', async ({ page }) => {
  await page.clock.install();
  await tuned(page, { device: 'phone', mac: 'none' });
  await demo(page, () => window.demo.setLimit({ kind: 'quota', until: Date.now() + 3_600_000 }));
  await page.clock.runFor(2500);
  await clearLog(page);
  await page.clock.fastForward('05:00');
  await page.clock.runFor(5000);
  expect(await timed(page)).toBe(0);
  await page.clock.fastForward('05:00');
  await page.clock.runFor(5000);
  expect(await timed(page)).toBeGreaterThan(0);
});

test('nothing is asked while hidden, and everything is read once on the way back', async ({ page }) => {
  await tuned(page);
  await setHidden(page, true);
  await page.waitForTimeout(500);
  await clearLog(page);
  await demo(page, () => window.demo.seek(window.demo.media().durMs - 300)); // a song ending asks nothing either
  await page.waitForTimeout(3500);
  expect(await count(page, '/')).toBe(0);
  await demo(page, () => window.demo.seek(1000));
  await setHidden(page, false);
  await page.waitForTimeout(900);
  expect(await count(page, STATE)).toBeGreaterThanOrEqual(1);
  expect(await count(page, '/controls/spotify/library?view=playlists')).toBe(1);
  expect(await count(page, '/session')).toBe(1);
  expect(await count(page, '/media')).toBeGreaterThanOrEqual(1);
});

test('coming back to Vehicle reads its numbers again at once', async ({ page }) => {
  await open(page);
  await at(page, '.sr-mode[data-mode="vehicle"]').click();
  await expect(at(page, '.sr-claude .sr-stat')).toHaveCount(3);
  await setHidden(page, true);
  await page.waitForTimeout(500);
  await clearLog(page);
  await page.waitForTimeout(2000);
  expect(await count(page, '/')).toBe(0);
  await setHidden(page, false);
  await page.waitForTimeout(400);
  expect(await count(page, '/quotas')).toBe(1);
  expect(await count(page, '/state')).toBe(1);
  expect(await count(page, STATE + '?fresh=1')).toBe(1);
});

test('the Mac is asked every 400 ms while it plays, and every 2 s after a minute paused', async ({ page }) => {
  await page.clock.install();
  await open(page);
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
  await clearLog(page);
  await page.clock.runFor(4000);
  expect(await count(page, '/media')).toBeGreaterThanOrEqual(7);
  await page.clock.fastForward('01:05');
  await page.clock.runFor(1000);
  await clearLog(page);
  await page.clock.runFor(10_000);
  const n = await count(page, '/media');
  expect(n).toBeGreaterThanOrEqual(3);
  expect(n).toBeLessThanOrEqual(6);
});

test('a Mac that is away is asked every 10 s', async ({ page }) => {
  await page.clock.install();
  await open(page, { mac: 'offline' });
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
  await page.clock.runFor(1000);
  await clearLog(page);
  await page.clock.runFor(30_000);
  const n = await count(page, '/media');
  expect(n).toBeGreaterThanOrEqual(2);
  expect(n).toBeLessThanOrEqual(4);
});

for (const mac of ['none', 'refused']) {
  test(`a Mac that is "${mac}" is not asked again until the app comes back`, async ({ page }) => {
    await page.clock.install();
    await open(page, { mac });
    await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
    await page.clock.runFor(2000);
    await clearLog(page);
    await page.clock.runFor(60_000);
    expect(await count(page, '/media')).toBe(0);
    await setHidden(page, true);
    await setHidden(page, false);
    await page.clock.runFor(20_000);
    expect(await count(page, '/media')).toBe(1);
  });
}

test("the Mac's numbers are asked only while Vehicle shows", async ({ page }) => {
  await page.clock.install();
  await open(page);
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
  await page.clock.runFor(3000);
  expect(await count(page, '/state')).toBe(0);
  expect(await count(page, '/quotas')).toBe(0);
  await at(page, '.sr-mode[data-mode="vehicle"]').click();
  await page.clock.runFor(5000);
  expect(await count(page, '/quotas')).toBe(1);
  const n = await count(page, '/state');
  expect(n).toBeGreaterThanOrEqual(4);
  expect(n).toBeLessThanOrEqual(6);
  await page.clock.fastForward('00:58');
  await page.clock.runFor(1000);
  expect(await count(page, '/quotas')).toBe(2);
  await at(page, '.sr-mode[data-mode="radio"]').click();
  await page.clock.runFor(1000);
  await clearLog(page);
  await page.clock.runFor(70_000);
  expect(await count(page, '/state')).toBe(0);
  expect(await count(page, '/quotas')).toBe(0);
});

test('a Mac that never answers neither delays nor dims the radio', async ({ page }) => {
  await open(page, {}, () => window.demo.respond('/media', { delay: 600_000 }));
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club', { timeout: 2000 });
  await at(page, '.sr-tune').click();
  await expect.poll(async () => (await spotify(page)).playing, { timeout: 2000 }).toBe(true);
  await expect(page.locator('body')).not.toHaveClass(/offline/);
  await expect(at(page, '.sr-line')).toBeHidden();
  expect(await at(page, '.sr-stations').evaluate((e) => getComputedStyle(e).opacity)).toBe('1');
  await expect(page.locator(PAGE)).toHaveClass(/sr-tuned/);
});

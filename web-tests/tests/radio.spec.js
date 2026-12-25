// The full-page tests of PhoneBox's spotify-radio.spec.js, against the standalone screen.
const { test, expect, open, at, demo, spotify, nowName, PAGE } = require('./helpers');

test('the screen reaches the screen edges and opens on the picker when nothing plays', async ({ page }) => {
  await open(page);
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
  await expect(page.locator(PAGE)).not.toHaveClass(/sr-tuned/);
  const box = await page.locator(PAGE).boundingBox();
  expect(box).toEqual({ x: 0, y: 0, ...page.viewportSize() });
  await expect(at(page, '.sr-cover:visible')).toHaveCount(6); // the centred third station: one to six, as on PhoneBox's own page
});

test('L1, R1, the arrow keys and a drag move the carousel', async ({ page }) => {
  await open(page);
  const name = at(page, '.sr-name');
  await expect(name).toHaveText('Palm Shadow Club');
  await page.getByRole('button', { name: 'Next playlist' }).click();
  await expect(name).toHaveText('Desert Run');
  await page.keyboard.press('ArrowRight');
  await expect(name).toHaveText('Skyline Afterhours');
  await page.getByRole('button', { name: 'Previous playlist' }).click();
  await expect(name).toHaveText('Desert Run');
  const box = await at(page, '.sr-carousel').boundingBox();
  const y = box.y + box.height / 2;
  await page.mouse.move(box.x + box.width * 0.7, y);
  await page.mouse.down();
  await page.mouse.move(box.x + box.width * 0.3, y, { steps: 8 });
  await page.mouse.up();
  await expect(name).not.toHaveText('Desert Run');
});

test('TUNE IN starts the centred playlist; a song in the list plays; RADIO STATIONS returns to it', async ({ page }) => {
  await open(page);
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
  await at(page, '.sr-tune').click();
  await expect(page.locator(PAGE)).toHaveClass(/sr-tuned/);
  await expect(at(page, '.sr-row')).toHaveCount(15);
  await expect.poll(async () => (await spotify(page)).context).toBe('spotify:playlist:radio00000000000000002');
  const row = at(page, '.sr-row').nth(3);
  const song = await row.locator('.sr-row-name').textContent();
  await row.click();
  await expect.poll(async () => (await spotify(page)).current.name).toBe(song);
  await expect(row).toHaveClass(/current/);
  await at(page, '.sr-player .sr-play').click();
  await expect.poll(async () => (await spotify(page)).playing).toBe(false);
  await expect(page.locator(PAGE)).not.toHaveClass(/sr-playing/);
  await at(page, '.sr-stations').click();
  await expect(page.locator(PAGE)).not.toHaveClass(/sr-tuned/);
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
});

test('a song that ends makes way for the next one', async ({ page }) => {
  await open(page, { radio: 'tuned' });
  const current = at(page, '.sr-row.current .sr-row-name');
  await expect(current).toBeVisible();
  const first = await current.textContent();
  await demo(page, () => window.demo.seek(window.demo.media().durMs - 500));
  await expect(current).not.toHaveText(first, { timeout: 10_000 });
});

test('reduced motion stops the drift and the row bars', async ({ page }) => {
  await page.emulateMedia({ reducedMotion: 'reduce' });
  await open(page, { radio: 'tuned' });
  await expect(at(page, '.sr-row.current')).toBeVisible();
  for (const selector of ['.sr-bg .sr-move', '.sr-row.current .sr-eq i']) {
    expect(await at(page, selector).first().evaluate((e) => getComputedStyle(e).animationName)).toBe('none');
  }
});

test('names from Spotify are text, never markup', async ({ page }) => {
  await open(page);
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
  await demo(page, () => window.demo.respond('/controls/spotify/library?view=playlist&', { body: { connected: true, more: false,
    items: [{ id: 'spotify:track:x', name: '<img src=x onerror="window.__pwned=1">', artist: 'A', duration: 1000, image: null }] } }));
  await at(page, '.sr-tune').click();
  await expect(at(page, '.sr-row-name').first()).toHaveText('<img src=x onerror="window.__pwned=1">');
  expect(await page.evaluate(() => window.__pwned)).toBeUndefined();
});

test('the date and time stand above the place line, and the song list starts under both', async ({ page }) => {
  await page.clock.setFixedTime(new Date(2026, 11, 24, 20, 52));
  await open(page, { radio: 'tuned' });
  await expect(at(page, '.sr-date')).toHaveText('Thu 24 Dec');
  await expect(at(page, '.sr-time')).toHaveText('20:52');
  await expect(at(page, '.sr-row.current')).toBeVisible();
  const [when, place, list] = await Promise.all(['.sr-when', '.sr-place', '.sr-panel'].map((s) => at(page, s).boundingBox()));
  expect(when.y).toBeLessThan(place.y);
  expect(Math.abs(when.x + when.width - (place.x + place.width))).toBeLessThan(2);
  expect(list.y).toBeGreaterThan(place.y + place.height);
});

test('VEHICLE, above RADIO, shows the computer and Claude in place of the carousel', async ({ page }) => {
  await open(page);
  await expect(at(page, '.sr-mode')).toHaveText(['Vehicle', 'Radio', 'On demand']);
  await expect(at(page, '.sr-mode.on')).toHaveText('Radio');
  await expect(at(page, '.sr-cols')).toBeHidden();
  await at(page, '.sr-mode[data-mode="vehicle"]').click();
  await expect(at(page, '.sr-mac .sr-col-title')).toHaveText('DESK-PC');
  await expect(at(page, '.sr-mac .sr-stat-label')).toHaveText(['CPU', 'GPU', 'RAM', 'Network']);
  await expect(at(page, '.sr-claude .sr-stat-label')).toHaveText(['5-hour session', 'Weekly', 'Weekly · Fable']);
  await expect(at(page, '.sr-claude .sr-stat-value')).toHaveText(['34%', '52%', '9%']);
  await expect(at(page, '.sr-claude .sr-stat-detail').first()).toHaveText(/^Resets in 2h \d+m$/);
  for (const selector of ['.sr-carousel', '.sr-nav', '.sr-info', '.sr-tune']) await expect(at(page, selector)).toBeHidden();
  await at(page, '.sr-mode[data-mode="radio"]').click();
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
  await expect(at(page, '.sr-cols')).toBeHidden();
});

test('Vehicle fits the screen', async ({ page }) => {
  await open(page);
  await at(page, '.sr-mode[data-mode="vehicle"]').click();
  await expect(at(page, '.sr-claude .sr-stat')).toHaveCount(3);
  await page.waitForTimeout(500); // the columns slide in
  const size = page.viewportSize();
  const [cols, place] = await Promise.all(['.sr-cols', '.sr-place'].map((s) => at(page, s).boundingBox()));
  expect(cols.y).toBeGreaterThan(place.y + place.height);
  expect(cols.x + cols.width).toBeLessThanOrEqual(size.width);
  expect(cols.y + cols.height).toBeLessThanOrEqual(size.height);
});

test('usage near its limit turns amber then red, and each Claude account is named', async ({ page }) => {
  await open(page, {}, () => {
    const limit = (label, percent) => ({ label, percent, resetsAt: null, windowSec: null });
    window.demo.setQuotas({ providers: [
      { id: 'claude', name: 'Claude', updatedAt: Date.now(), limits: [limit('Weekly', 82)] },
      { id: 'claude@work', name: 'Claude · work', updatedAt: Date.now(), limits: [limit('Weekly', 96)] },
      { id: 'claude@old', name: 'Claude · old', updatedAt: null, error: 'No Claude Code sign-in in this folder', limits: [] },
    ] });
  });
  await at(page, '.sr-mode[data-mode="vehicle"]').click();
  const stats = at(page, '.sr-claude .sr-stat');
  await expect(stats).toHaveCount(2);
  await expect(stats.nth(0)).toHaveClass(/sr-warm/);
  await expect(stats.nth(1)).toHaveClass(/sr-hot/);
  await expect(at(page, '.sr-claude .sr-stat-detail')).toHaveText(['Main', 'work']);
  await expect(at(page, '.sr-claude .sr-col-note')).toHaveText('old: No Claude Code sign-in in this folder');
});

test.describe('an iPad in Turkish', () => {
  test.use({ locale: 'tr-TR' });
  test('keeps the screen in English: units, reset times and capitals', async ({ page }) => {
    await open(page);
    await at(page, '.sr-mode[data-mode="vehicle"]').click();
    const stats = at(page, '.sr-claude .sr-stat-detail');
    await expect(stats.first()).toHaveText(/^Resets in 2h \d+m$/);
    await expect(stats.nth(1)).toHaveText('Resets in 3d');
    await expect(at(page, '.sr-mac .sr-stat-value').nth(3)).toHaveText(/^\d+(\.\d)? [KMG]?B\/s$/);
    await expect(at(page, '.sr-mac .sr-stat-detail').nth(3)).toHaveText(/^Up \d+(\.\d)? [KMG]?B\/s · \d+ ms$/);
    expect(await at(page, '.sr-mode').first().innerText()).toBe('VEHICLE');
  });
});

test('the song is the big line, with the artist and the playlist under it and its own cover', async ({ page }) => {
  await open(page, { radio: 'tuned' });
  await expect(at(page, '.sr-row.current')).toBeVisible();
  const { current } = await spotify(page);
  await expect(nowName(page)).toHaveText(current.name);
  await expect(at(page, '.sr-player .sr-now-song')).toHaveText(current.artist + ' · Neon Coast FM');
  await expect(at(page, '.sr-now-cover')).toBeVisible();
});

test('Next and Previous show their song at once, and a late Spotify answer never brings the old one back', async ({ page }) => {
  await open(page, { radio: 'tuned' });
  await expect(at(page, '.sr-row.current')).toBeVisible();
  const before = await spotify(page), first = before.current.name, second = before.queue[0].name;
  await expect(nowName(page)).toHaveText(first);
  await page.evaluate(() => {
    window.demo.hold(3000);
    window.__names = [];
    const el = document.querySelector('.sr-player .sr-now-name');
    new MutationObserver(() => window.__names.push(el.textContent)).observe(el, { childList: true });
  });
  await page.getByRole('button', { name: 'Next song' }).click();
  await expect(nowName(page)).toHaveText(second, { timeout: 500 });
  await expect(at(page, '.sr-row.current .sr-row-name')).toHaveText(second);
  await page.waitForTimeout(7000);
  // the screen may redraw the old name before the tap; once the new one has shown, only it may follow
  const names = await page.evaluate(() => window.__names), shown = names.indexOf(second);
  expect(names.slice(0, shown).every((name) => name === first)).toBe(true);
  expect([...new Set(names.slice(shown))]).toEqual([second]);
  await page.getByRole('button', { name: 'Previous song' }).click();
  await expect(nowName(page)).toHaveText(first, { timeout: 500 });
});

test('a change made on the Mac shows within the quick media read', async ({ page }) => {
  await open(page, { radio: 'tuned' });
  await expect(at(page, '.sr-row.current')).toBeVisible();
  const second = (await spotify(page)).queue[0].name;
  await demo(page, () => window.demo.macNext());
  await expect(nowName(page)).toHaveText(second, { timeout: 900 });
  await expect(at(page, '.sr-row.current .sr-row-name')).toHaveText(second);
});

test("the wave is the song's own, still, with the part played in pink", async ({ page }) => {
  await open(page, { radio: 'tuned' });
  const wave = at(page, '.sr-player .sr-wave');
  await expect(wave).toHaveAttribute('aria-hidden', 'true');
  await expect.poll(async () => Number(await wave.getAttribute('data-bars'))).toBeGreaterThanOrEqual(20);
  await page.waitForTimeout(1000);
  const shape = () => wave.locator('canvas').first().evaluate((c) => c.toDataURL());
  const clip = () => wave.locator('.sr-wave-played').evaluate((c) => c.style.clipPath);
  const [shapeBefore, clipBefore] = [await shape(), await clip()];
  await expect(wave.locator('.sr-elapsed')).toHaveText(/^\d+:\d\d$/);
  await page.waitForTimeout(2500);
  expect(await clip()).not.toBe(clipBefore);
  expect(await shape()).toBe(shapeBefore);
});

test("the slider sets Spotify's volume", async ({ page }) => {
  await open(page, { radio: 'tuned' });
  const slider = at(page, '.sr-player .sr-vol');
  await expect(slider).toHaveValue('60');
  await slider.fill('23');
  await expect.poll(async () => (await spotify(page)).volume).toBe(23);
});

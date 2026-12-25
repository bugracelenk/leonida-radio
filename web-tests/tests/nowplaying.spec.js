const { test, expect, open, at, demo, posts, clearLog, nowName, PAGE } = require('./helpers');

const button = (page) => at(page, '.sr-np');

test('after RADIO STATIONS, NOW PLAYING opens the tuned-in list and sends no command', async ({ page }) => {
  await open(page, { radio: 'tuned' });
  await expect(at(page, '.sr-row.current')).toBeVisible();
  const song = await nowName(page).textContent();
  await at(page, '.sr-stations').click();
  await expect(page.locator(PAGE)).not.toHaveClass(/sr-tuned/);
  await expect(button(page)).toContainText(song);
  await expect(button(page)).toHaveAttribute('aria-label', `Now playing: ${song}`);
  await clearLog(page);
  await button(page).click();
  await expect(page.locator(PAGE)).toHaveClass(/sr-tuned/);
  await expect(at(page, '.sr-row.current .sr-row-name')).toHaveText(song);
  await page.waitForTimeout(800);
  expect(await posts(page)).toEqual([]);
});

test('NOW PLAYING shows in Radio, On demand and Vehicle, also when paused', async ({ page }) => {
  await open(page);
  await expect(button(page)).toBeVisible();
  for (const mode of ['demand', 'vehicle', 'radio']) {
    await at(page, `.sr-mode[data-mode="${mode}"]`).click();
    await expect(button(page)).toBeVisible();
  }
  await at(page, '.sr-mode[data-mode="vehicle"]').click();
  await button(page).click();
  await expect(page.locator(PAGE)).toHaveClass(/sr-tuned/);
  await at(page, '.sr-stations').click();
  await expect(at(page, '.sr-mode.on')).toHaveText('Radio');
});

test('NOW PLAYING is hidden when no song is loaded', async ({ page }) => {
  await open(page, { device: null, mac: 'none' });
  await expect(at(page, '.sr-name')).not.toBeEmpty();
  await page.waitForTimeout(1200);
  await expect(button(page)).toBeHidden();
});

for (const [what, song] of [
  ['a podcast', { id: 'spotify:episode:1', name: 'The Night Shift, part 3', artist: '', duration: null, image: null, context: 'spotify:show:1' }],
  ['a song outside the playlists', { id: 'spotify:track:elsewhere', name: 'Elsewhere', artist: 'Nobody', duration: 200000, image: null, context: null }],
]) {
  test(`${what} opens the up-next list without an error`, async ({ page }) => {
    await open(page, { radio: 'tuned' });
    await expect(at(page, '.sr-row.current')).toBeVisible();
    await at(page, '.sr-stations').click();
    await demo(page, (value) => window.demo.setSpecial(value), song);
    await expect(button(page)).toContainText(song.name, { timeout: 15_000 });
    await button(page).click();
    await expect(at(page, '.sr-row.current .sr-row-name')).toHaveText(song.name);
    await expect(at(page, '.sr-row')).not.toHaveCount(1);
  });
}

test('NOW PLAYING keeps clear of the other parts of the picker', async ({ page }) => {
  await open(page);
  await expect(button(page)).toBeVisible();
  await page.waitForTimeout(500);
  const boxes = await Promise.all(['.sr-np', '.sr-tune', '.sr-mark', '.sr-info'].map((s) => at(page, s).boundingBox()));
  const [np, tune, mark, info] = boxes;
  const overlap = (a, b) => a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height;
  for (const other of [tune, mark, info]) expect(overlap(np, other)).toBe(false);
  const size = page.viewportSize();
  if (size.height > size.width) expect(np.y + np.height).toBeLessThanOrEqual(tune.y);
  else expect(Math.abs(np.y + np.height - (tune.y + tune.height))).toBeLessThan(2);
});

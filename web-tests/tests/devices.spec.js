const { test, expect, open, at, demo, spotify, asked, count, posts, clearLog, playIcon, PAGE } = require('./helpers');

const list = (page) => page.getByRole('dialog', { name: 'Play music on' });
const rows = (page) => at(page, '.sr-devrows .sr-dev');
const row = (page, id) => at(page, `.sr-devrows .sr-dev[data-id="${id}"]`);
const DEVICES = '/controls/spotify/devices';
const tuned = async (page, options, before) => {
  await open(page, { radio: 'tuned', ...options }, before);
  await expect(at(page, '.sr-row.current')).toBeVisible();
};
const openList = async (page) => {
  await at(page, '.sr-devbtn').click();
  await expect(rows(page).first()).toBeVisible();
};
const LONG = 'The Living Room Speaker That Has A Very Long Name Indeed Sixty';

test('the device button names the device, the active one is marked and restricted ones are dimmed', async ({ page }) => {
  await tuned(page, {}, () => window.demo.setDevices([
    { id: 'mac', name: 'Mac mini', type: 'computer', restricted: false },
    { id: 'tv', name: 'Lounge TV', type: 'tv', restricted: true },
  ]));
  await expect(at(page, '.sr-devbtn')).toHaveText('Mac mini');
  await openList(page);
  await expect(row(page, 'mac')).toHaveAttribute('aria-current', 'true');
  await expect(row(page, 'tv')).not.toHaveAttribute('aria-current', 'true');
  await expect(row(page, 'tv')).toBeDisabled();
  expect(Number(await row(page, 'tv').evaluate((e) => getComputedStyle(e).opacity))).toBeLessThan(1);
});

test('the list is read again every 5 s only while open', async ({ page }) => {
  await page.clock.install();
  await tuned(page);
  expect(await count(page, DEVICES)).toBe(0);
  await openList(page);
  expect(await count(page, DEVICES)).toBe(1);
  await page.clock.runFor(10_500);
  expect(await count(page, DEVICES)).toBe(3);
  await at(page, '.sr-devbtn').click({ force: true }); // the button lies under the list's backdrop: a tap there closes it
  await expect(list(page)).toBeHidden();
  await page.clock.runFor(12_000);
  expect(await count(page, DEVICES)).toBe(3);
  await openList(page);
  expect(await count(page, DEVICES)).toBe(4);
});

for (const [was, playing] of [['playing', true], ['paused', false]]) {
  test(`moving music that is ${was} keeps it ${was}`, async ({ page }) => {
    await tuned(page);
    if (!playing) {
      await at(page, '.sr-player .sr-play').click();
      await expect(playIcon(page)).toHaveAttribute('data-icon', 'play');
    }
    await openList(page);
    await clearLog(page);
    await row(page, 'phone').click();
    await expect(row(page, 'phone')).toHaveAttribute('aria-current', 'true');
    expect(await posts(page)).toEqual([`POST /controls/spotify/action/device?id=phone&play=${playing}`]);
    await expect(at(page, '.sr-devbtn')).toHaveText('iPhone');
    expect((await spotify(page)).playing).toBe(playing);
    await expect(playIcon(page)).toHaveAttribute('data-icon', playing ? 'pause' : 'play');
  });
}

test('the row shows progress until Spotify confirms', async ({ page }) => {
  await tuned(page);
  await openList(page);
  await demo(page, () => window.demo.respond('/controls/spotify/action/device', { delay: 1500, times: 1 }));
  await row(page, 'phone').click();
  await expect(row(page, 'phone')).toHaveAttribute('aria-busy', 'true');
  await expect(row(page, 'phone').locator('.sr-dev-wait')).toBeVisible();
  await expect(row(page, 'phone')).toHaveAttribute('aria-current', 'true');
  await expect(row(page, 'phone')).not.toHaveAttribute('aria-busy', 'true');
});

test('TUNE IN with no active device opens the list, and picking one starts the station there', async ({ page }) => {
  await open(page, { device: null });
  await expect(at(page, '.sr-name')).toHaveText('Neon Coast FM'); // nothing plays anywhere: the first station
  await page.keyboard.press('ArrowRight');
  await page.keyboard.press('ArrowRight');
  await expect(at(page, '.sr-name')).toHaveText('Palm Shadow Club');
  await at(page, '.sr-tune').click();
  await expect(list(page)).toBeVisible();
  await expect(page.locator(PAGE)).toHaveClass(/sr-tuned/);
  // behind the list: the station asked for, not the song the Mac was left on
  await expect(at(page, '.sr-row')).toHaveCount(15);
  await clearLog(page);
  await row(page, 'ipad').click();
  await expect(list(page)).toBeHidden();
  expect(await posts(page)).toEqual(['POST /controls/spotify/action/play-playlist?id=spotify%3Aplaylist%3Aradio00000000000000002&device=ipad']);
  const state = await spotify(page);
  expect(state).toMatchObject({ playing: true, context: 'spotify:playlist:radio00000000000000002', device: { id: 'ipad' } });
  await expect(page.locator(PAGE)).toHaveClass(/sr-tuned/);
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'pause');
});

test('closing the list drops what was wanted and returns to the picker TUNE IN was tapped on', async ({ page }) => {
  await open(page, { device: null });
  await at(page, '.sr-tune').click();
  await expect(list(page)).toBeVisible();
  await page.mouse.click(8, 300); // outside the list
  await expect(list(page)).toBeHidden();
  await expect(page.locator(PAGE)).not.toHaveClass(/sr-tuned/);
  expect((await spotify(page)).current).toBeNull();
  // the list opened later by hand only moves: nothing waits
  await at(page, '.sr-tune').click();
  await expect(list(page)).toBeVisible();
  await page.keyboard.press('Escape');
  await expect(page.locator(PAGE)).not.toHaveClass(/sr-tuned/);
});

test('a song tapped with no active device plays on the device picked', async ({ page }) => {
  await open(page, { device: null, mac: 'none' });
  await at(page, '.sr-tune').click();
  await expect(list(page)).toBeVisible();
  await row(page, 'ipad').click();
  await expect(list(page)).toBeHidden();
  await demo(page, () => window.demo.setDevice(null));
  await clearLog(page);
  const song = at(page, '.sr-row').nth(4);
  const id = await song.getAttribute('data-id');
  await song.click();
  await expect(list(page)).toBeVisible();
  await expect(page.locator(PAGE)).toHaveClass(/sr-tuned/);
  await row(page, 'phone').click();
  await expect(list(page)).toBeHidden();
  expect((await posts(page)).at(-1)).toBe(`POST /controls/spotify/action/play-track?${new URLSearchParams({ id, playlist: 'spotify:playlist:radio00000000000000000', device: 'phone' })}`);
  expect((await spotify(page)).current.id).toBe(id);
});

test('play with no active device moves the music to the device picked and starts it', async ({ page }) => {
  await tuned(page);
  await at(page, '.sr-player .sr-play').click();
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'play');
  await demo(page, () => window.demo.respond('/controls/spotify/action/play', { body: { ok: false, error: 'No active device', code: 'no-device' }, times: 1 }));
  await at(page, '.sr-player .sr-play').click();
  await expect(list(page)).toBeVisible();
  await clearLog(page);
  await row(page, 'ipad').click();
  await expect(list(page)).toBeHidden();
  expect(await posts(page)).toEqual(['POST /controls/spotify/action/device?id=ipad&play=true']);
  await expect(playIcon(page)).toHaveAttribute('data-icon', 'pause');
});

test("a device that vanished before the tap shows Spotify's reason and reads the list again", async ({ page }) => {
  await tuned(page);
  await openList(page);
  await demo(page, () => window.demo.setDevices([{ id: 'mac', name: 'Mac mini', type: 'computer', restricted: false }]));
  await clearLog(page);
  await row(page, 'phone').click();
  await expect(page.locator('#toast')).toHaveText('Device not found');
  await expect(rows(page)).toHaveCount(1);
  expect(await count(page, DEVICES)).toBeGreaterThanOrEqual(1);
});

test('two devices with one name, a 60-letter name and 12 devices all stay usable', async ({ page }) => {
  await tuned(page, {}, () => window.demo.setDevices([
    { id: 'mac', name: 'Mac mini', type: 'computer', restricted: false },
    { id: 'a', name: 'iPad', type: 'tablet', restricted: false },
    { id: 'b', name: 'iPad', type: 'tablet', restricted: false },
    { id: 'long', name: 'The Living Room Speaker That Has A Very Long Name Indeed Sixty', type: 'speaker', restricted: false },
    ...Array.from({ length: 8 }, (_, i) => ({ id: 'n' + i, name: 'Speaker ' + i, type: 'speaker', restricted: false })),
  ]));
  expect(LONG.length).toBeGreaterThanOrEqual(60);
  await openList(page);
  await expect(rows(page)).toHaveCount(12);
  const size = page.viewportSize();
  const panel = await list(page).boundingBox();
  expect(panel.x).toBeGreaterThanOrEqual(0);
  expect(panel.y).toBeGreaterThanOrEqual(0);
  expect(panel.x + panel.width).toBeLessThanOrEqual(size.width);
  expect(panel.y + panel.height).toBeLessThanOrEqual(size.height);
  for (const box of await rows(page).evaluateAll((els) => els.map((e) => ({ h: e.offsetHeight, over: e.scrollWidth - e.clientWidth })))) {
    expect(box.h).toBeGreaterThanOrEqual(40);
    expect(box.over).toBeLessThanOrEqual(0);
  }
  await expect(at(page, '.sr-devopen')).toBeVisible();
  await row(page, 'b').click();
  await expect(row(page, 'b')).toHaveAttribute('aria-current', 'true');
  await expect(row(page, 'a')).not.toHaveAttribute('aria-current', 'true');
  await row(page, 'n7').click(); // the last one, scrolled to
  await expect(row(page, 'n7')).toHaveAttribute('aria-current', 'true');
  await row(page, 'long').click();
  await expect(row(page, 'long')).toHaveAttribute('aria-current', 'true');
  // the long name is cut off, not the other controls
  const [button, player] = await Promise.all([at(page, '.sr-devbtn').boundingBox(), at(page, '.sr-player .sr-now').boundingBox()]);
  expect(button.x + button.width).toBeLessThanOrEqual(player.x + player.width + 1);
});

test('the slider dims when the device has no volume to set', async ({ page }) => {
  await tuned(page);
  await expect(at(page, '.sr-vol')).toBeEnabled();
  await demo(page, () => window.demo.setDevices([{ id: 'mac', name: 'Mac mini', type: 'computer', restricted: false, noVolume: true }]));
  await expect(at(page, '.sr-vol')).toBeDisabled({ timeout: 15_000 });
  await expect(at(page, '.sr-volbox')).toHaveClass(/sr-vol-none/);
});

test('the last row opens Spotify on this iPad', async ({ page }) => {
  await tuned(page);
  await openList(page);
  await page.getByRole('button', { name: 'Open Spotify on this iPad' }).click();
  await expect.poll(() => asked(page, '/session/open-spotify')).toEqual(['POST /session/open-spotify']);
});

// Screenshots for a look by eye: SHOTS=<folder> npx playwright test shots
const { test, open, at, demo } = require('./helpers');

const dir = process.env.SHOTS;
test.skip(!dir, 'set SHOTS to a folder to take screenshots');

const shot = async (page, name) => {
  await page.waitForTimeout(1600); // fades and slides
  const { width, height } = page.viewportSize();
  await page.screenshot({ path: `${dir}/${name}-${width}x${height}.png` });
};

test('picker, tuned in, device list, vehicle', async ({ page }) => {
  await open(page);
  await at(page, '.sr-np').waitFor();
  await shot(page, 'picker');
  await at(page, '.sr-tune').click();
  await at(page, '.sr-row.current').waitFor();
  await shot(page, 'tuned');
  await at(page, '.sr-devbtn').click();
  await at(page, '.sr-devrows .sr-dev').first().waitFor();
  await shot(page, 'devices');
  await page.keyboard.press('Escape');
  await at(page, '.sr-stations').click();
  await at(page, '.sr-mode[data-mode="vehicle"]').click();
  await shot(page, 'vehicle');
});

test('connect', async ({ page }) => {
  await open(page, { auth: 'expired' });
  await at(page, '.sr-connectbtn').waitFor();
  await shot(page, 'connect');
});

test('pair, offline and many devices', async ({ page }) => {
  await open(page, { mac: 'none' });
  await at(page, '.sr-mode[data-mode="vehicle"]').click();
  await shot(page, 'pair');
  await demo(page, () => window.demo.setDevices([
    { id: 'mac', name: 'Mac mini', type: 'computer', restricted: false },
    { id: 'long', name: 'The Living Room Speaker That Has A Very Long Name Indeed Sixty', type: 'speaker', restricted: false },
    { id: 'tv', name: 'Lounge TV', type: 'tv', restricted: true },
    ...Array.from({ length: 9 }, (_, i) => ({ id: 'n' + i, name: 'Speaker ' + i, type: 'speaker', restricted: false })),
  ]));
  await at(page, '.sr-mode[data-mode="radio"]').click();
  await at(page, '.sr-tune').click();
  await at(page, '.sr-devbtn').click();
  await at(page, '.sr-devrows .sr-dev').first().waitFor();
  await shot(page, 'many-devices');
  await page.keyboard.press('Escape');
  await demo(page, () => window.demo.respond('/controls/spotify/state', { status: 503, body: { error: 'offline', code: 'offline' } }));
  await at(page, '.sr-line').waitFor({ timeout: 15_000 });
  await shot(page, 'offline');
});

const { test: base, expect } = require('@playwright/test');
const path = require('path');

const DEMO = path.join(__dirname, '..', 'demo.js');
const PAGE = '#radio';

// every test also checks that the page raised no error (a CSP refusal is one)
const test = base.extend({
  errors: [async ({ page }, use) => {
    const errors = [];
    page.on('pageerror', (e) => errors.push(String(e)));
    // radio/logo.png is optional: without it the browser reports a 404 and the project's logo is shown
    page.on('console', (m) => { if (m.type() === 'error' && !m.location().url.endsWith('/radio/logo.png')) errors.push(m.text()); });
    await use(errors);
    expect(errors).toEqual([]);
  }, { auto: true }],
});

/** Opens the screen on made-up data. `before` runs in the page after the demo and before the screen (window.demo). */
async function open(page, options = {}, before) {
  await page.addInitScript((o) => { window.__demoOptions = o; }, { radio: 'picker', ...options });
  await page.addInitScript({ path: DEMO });
  if (before) await page.addInitScript(before);
  await page.goto('/');
}
const at = (page, selector) => page.locator(`${PAGE} ${selector}`);
const demo = (page, fn, arg) => page.evaluate(fn, arg);
const spotify = (page) => page.evaluate(() => window.demo.spotify());
/** The requests made so far whose path starts with `prefix`, as "METHOD path". */
const asked = (page, prefix = '/') => page.evaluate((p) => window.demo.log.filter((e) => e.path.startsWith(p)).map((e) => `${e.method} ${e.path}`), prefix);
const count = async (page, prefix) => (await asked(page, prefix)).length;
const posts = async (page) => (await asked(page)).filter((x) => x.startsWith('POST /controls/'));
const clearLog = (page) => page.evaluate(() => window.demo.clearLog());
const playIcon = (page) => at(page, '.sr-player .sr-play .sr-ico');
const nowName = (page) => at(page, '.sr-player .sr-now-name');

/** As when the iPad app goes to the background and back. */
const setHidden = (page, hidden) => page.evaluate((value) => {
  Object.defineProperty(document, 'hidden', { configurable: true, get: () => value });
  Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => (value ? 'hidden' : 'visible') });
  document.dispatchEvent(new Event('visibilitychange'));
}, hidden);

module.exports = { test, expect, open, at, demo, spotify, asked, count, posts, clearLog, playIcon, nowName, setHidden, PAGE };

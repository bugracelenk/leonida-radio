// The screen in WebKit, at the iPad's two orientations (12.9", points).
const { defineConfig } = require('@playwright/test');

const PORT = Number(process.env.PORT) || 8793;

module.exports = defineConfig({
  testDir: './tests',
  timeout: 45_000,
  fullyParallel: true,
  forbidOnly: !!process.env.CI,
  reporter: 'list',
  use: { browserName: 'webkit', baseURL: `http://127.0.0.1:${PORT}/`, hasTouch: false, trace: 'retain-on-failure' },
  projects: [
    { name: 'landscape', use: { viewport: { width: 1366, height: 1024 } } },
    { name: 'portrait', use: { viewport: { width: 1024, height: 1366 } } },
  ],
  webServer: { command: `node serve.js ${PORT}`, url: `http://127.0.0.1:${PORT}/`, reuseExistingServer: false },
});

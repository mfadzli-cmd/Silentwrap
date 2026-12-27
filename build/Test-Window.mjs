// Clicks through the real Silentwrap window on Windows, with a real download.
//
//   npm install --no-save playwright-core
//   node build/Test-Window.mjs target/release/silentwrap-app.exe [folder for screenshots]
//
// The program has to be built with a debugging port: see .github/workflows/rust.yml.
// It changes the proxy of the current Windows user for a moment, so it only runs
// where SILENTWRAP_DISPOSABLE_MACHINE is 1.

import assert from 'node:assert/strict';
import { execFileSync, spawn } from 'node:child_process';
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { setTimeout as sleep } from 'node:timers/promises';
import { chromium } from 'playwright-core';

assert.equal(process.env.SILENTWRAP_DISPOSABLE_MACHINE, '1', 'This test only runs on a machine you can throw away.');
const [exe, screenshots = 'screenshots'] = process.argv.slice(2);
const PORT = 9333;
const PROXY_KEY = 'HKCU\\Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings';

const { apps } = JSON.parse(readFileSync(new URL('../catalog/catalog.json', import.meta.url), 'utf8'));
const notepad = apps.find((app) => app.id === 'notepad-plus-plus');
const packageName = `Notepad++_${notepad.version}`;

const work = mkdtempSync(join(tmpdir(), 'silentwrap-window-'));
const packages = join(work, 'Packages');
mkdirSync(screenshots, { recursive: true });

function setProxy(on) {
  const add = (...args) => execFileSync('reg', ['add', PROXY_KEY, '/f', ...args], { stdio: 'ignore' });
  // Nothing listens there, so every connection is refused.
  add('/v', 'ProxyServer', '/d', '127.0.0.1:9');
  add('/v', 'ProxyEnable', '/t', 'REG_DWORD', '/d', on ? '1' : '0');
}

// The app list to test is the one in this repository, not the published one.
const app = spawn(resolve(exe), ['--no-update'], {
  env: {
    ...process.env,
    // An empty folder, so the installer really is downloaded.
    LOCALAPPDATA: work,
  },
  stdio: 'inherit',
});

async function connect() {
  for (let attempt = 0; ; attempt += 1) {
    try {
      const browser = await chromium.connectOverCDP(`http://127.0.0.1:${PORT}`);
      const page = browser.contexts()[0]?.pages()[0];
      if (page) return page;
      await browser.close();
    } catch (error) {
      if (attempt >= 60) throw error;
    }
    assert(attempt < 60 && app.exitCode === null, 'The window did not open.');
    await sleep(500);
  }
}

const step = (text) => console.log(`  ok  ${text}`);

try {
  const page = await connect();
  page.setDefaultTimeout(30_000);
  const problems = [];
  page.on('pageerror', (error) => problems.push(String(error)));
  page.on('console', (message) => message.type() === 'error' && problems.push(message.text()));

  const click = (name) => page.getByRole('button', { name, exact: true }).first().click();
  const title = (name) => page.getByRole('heading', { level: 1, name }).waitFor({ timeout: 120_000 });
  const picture = (name) => page.screenshot({ path: join(screenshots, `${name}.png`) });
  const background = () => page.evaluate(() => getComputedStyle(document.body).backgroundColor);

  /** Windows can take a moment to use a changed proxy, so this checks again until it does. */
  const checkNetworkUntil = async (wanted) => {
    await click('Check my network');
    for (let tries = 1; ; tries += 1) {
      const result = page.getByRole('heading', { level: 2, name: /reach every address|had a problem/ });
      await result.waitFor({ timeout: 60_000 });
      const text = await result.textContent();
      if (text === wanted) {
        console.log(`      (Windows used the changed proxy at try ${tries})`);
        return;
      }
      assert(tries < 20, `The network check still says "${text}".`);
      await sleep(1000);
      await click('Check again');
      await page.getByText('Checking…').waitFor({ state: 'detached', timeout: 60_000 });
    }
  };

  await title(/Patch the apps/);
  await page.getByLabel('Theme').selectOption('light');
  assert.equal(await background(), 'rgb(244, 246, 250)');
  await page.getByLabel('Theme').selectOption('dark');
  assert.equal(await background(), 'rgb(17, 22, 31)');
  await picture('pick-dark');
  await page.getByLabel('Theme').selectOption('light');
  step('the light and dark themes change the page');

  await page.getByRole('checkbox', { name: 'Notepad++' }).check();
  await picture('pick');
  await click('Set options');
  await page.getByLabel(/own updater/).check();
  await page.getByText('/S /noUpdater').waitFor();
  await picture('options');
  step('an option changes the command that will run');

  await click('Choose where to export');
  await page.getByLabel('Save in').fill(packages);
  await picture('export');

  setProxy(true);
  await checkNetworkUntil('3 of 3 addresses had a problem');
  await page.locator('.step', { hasText: 'Export' }).click();
  assert.equal(await page.getByLabel('Save in').inputValue(), packages);
  await click('Make 1 package');
  await title('No package was made');
  await picture('blocked-list');
  await page.getByRole('button', { name: 'See what to do', exact: true }).last().click();
  await title(/download looks blocked/);
  const request = await page.getByLabel('Request for your security team').textContent();
  assert.match(request, /github\.com[\s\S]*443[\s\S]*SHA-256/);
  await click('Copy request');
  await page.getByRole('button', { name: 'Copied', exact: true }).waitFor();
  const clipboard = execFileSync('powershell', ['-NoProfile', '-Command', 'Get-Clipboard -Raw'], { encoding: 'utf8' });
  assert.match(clipboard, /Please allow these downloads/);
  await picture('blocked');
  step('a blocked download gives a request that can be copied');

  setProxy(false);
  await checkNetworkUntil('This PC can reach every address');
  await picture('network');
  step('the network check sees the block, and that it is gone');

  await click('Back to packages');
  await click('Try Notepad++ again');
  await title('Your package is ready');
  await page.getByText('Detection rule').waitFor();
  await picture('ready');
  const folder = join(packages, packageName);
  for (const file of [`${packageName}.intunewin`, 'intune-settings.txt', 'report.html']) {
    assert(existsSync(join(folder, file)), `${file} is missing`);
  }
  step('trying again makes the package');

  const wrong = join(work, 'wrong.exe');
  writeFileSync(wrong, 'not the installer');
  const useFile = (file) => page.evaluate(
    ([file, folder]) => window.__TAURI__.core
      .invoke('make_from_file', { job: { id: 'notepad-plus-plus', options: [], files: {}, everyone: false, settings: '' }, to: 'folder', folder, file })
      .catch((error) => `refused: ${error}`),
    [file, join(work, 'From file')],
  );
  assert.match(await useFile(wrong), /^refused: .*SHA-256/);
  const downloaded = join(work, 'Silentwrap', 'Downloads', notepad.installer.file_name);
  assert(existsSync(join(await useFile(downloaded), 'install.cmd')));
  step('a file from elsewhere is used only if it is the tested one');

  await click('Patch more apps');
  const putty = apps.find((app) => app.id === 'putty');
  const own = join(work, 'My own.msi');
  const answer = await fetch(putty.installer.url);
  assert(answer.ok, `PuTTY's download answered ${answer.status}`);
  writeFileSync(own, Buffer.from(await answer.arrayBuffer()));
  const drop = (path) => page.evaluate(
    (path) => window.__TAURI__.event.emit('tauri://drag-drop', { paths: [path], position: { x: 1, y: 1 } }), path);
  await drop(wrong);
  await page.getByText('look like a working .exe').waitFor();
  await drop(own);
  await page.getByText('Not tested by us').waitFor();
  await picture('own');
  await click('Set options');
  await page.getByLabel('Extra installer settings (optional)').fill('MYKEY="a b"');
  await page.getByText(/\/qn \/norestart .*MYKEY="a b"/).waitFor();
  await picture('own-options');
  await click('Choose where to export');
  await page.getByText('Something else').click();
  await click('Make 1 package');
  await title('Your package is ready');
  await picture('own-ready');
  const made = readdirSync(packages).filter((name) => name.startsWith('PuTTY'));
  assert(existsSync(join(packages, made[0], 'My own.msi')), `The packages are ${made}`);
  step('an .msi of your own becomes a package');

  // These two say in the file which switches they take. The app tests have the other kinds.
  const releases = 'https://github.com';
  for (const [name, url, switches] of [
    ['WinMerge', `${releases}/WinMerge/winmerge/releases/download/v2.16.60.2/WinMerge-2.16.60.2-x64-Setup.exe`, ['/VERYSILENT', '/NORESTART']],
    ['WiX', `${releases}/wixtoolset/wix/releases/download/v7.0.1/WixAdditionalTools.exe`, ['/quiet', '/norestart']],
  ]) {
    await click('Patch more apps');
    const setup = join(work, `${name} setup.exe`);
    const file = await fetch(url);
    assert(file.ok, `${name}'s download answered ${file.status}`);
    writeFileSync(setup, Buffer.from(await file.arrayBuffer()));
    await drop(setup);
    await title('Which app does it install?');
    assert.equal(await page.getByLabel('Silent switches').count(), 0, `${name}'s installer isn't recognised`);
    execFileSync(setup, switches, { timeout: 300_000 });
    await click('Look again');
    await page.getByRole('radio', { name: new RegExp(`^${name}`) }).first().check();
    await picture(`exe-${name}`);
    await click('Use this app');
    await title(/Patch the apps/);
    await click('Set options');
    await page.getByLabel('Install command file').filter({ hasText: 'setup.exe' }).waitFor();
    await picture(`exe-${name}-options`);
    await page.getByRole('radio', { name: 'Every PC' }).check();
    await click('Choose where to export');
    await page.getByText('Something else').click();
    await click('Make 1 package');
    await title('Your package is ready');
    const one = readdirSync(packages).filter((folder) => folder.startsWith(name));
    assert.equal(one.length, 1, `The packages are ${one}`);
    const cwd = join(packages, one[0]);
    // Intune starts the commands from a 32-bit process.
    const run = (command) => execFileSync(join(process.env.windir, 'SysWOW64', 'cmd.exe'), ['/c', command], { cwd, timeout: 300_000, stdio: 'inherit' });
    // TEMPORARY: what is there after each step.
    const look = (when) => {
      console.log(`--- ${name} ${when} ${new Date().toISOString()}`);
      if (name === 'WiX') execFileSync('pwsh', ['-NoProfile', '-Command', `Get-Content '${cwd}\\uninstall.cmd' | Select-String exe; Get-ChildItem 'C:\\ProgramData\\Package Cache' -Recurse -Filter *setup* | % FullName; Get-ItemProperty HKLM:\\SOFTWARE\\*\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\*, HKLM:\\SOFTWARE\\Microsoft\\Windows\\CurrentVersion\\Uninstall\\* | ? DisplayName -like 'WiX*' | fl PSPath, DisplayName, BundleCachePath, UninstallString; Get-Process | ? Path -like '*setup*' | ft Path, StartTime`], { stdio: 'inherit' });
    };
    try {
      look('start');
      run('uninstall.cmd');
      look('uninstalled');
      run('install.cmd');
      look('installed');
      run('uninstall.cmd');
    } catch (error) {
      execFileSync('pwsh', ['-NoProfile', '-Command', "Get-ChildItem $env:TEMP -Filter *.log | Sort-Object LastWriteTime | Select-Object -Last 8 | % { \"=== $($_.Name)\"; Get-Content $_.FullName -Tail 90 }"], { stdio: 'inherit' });
      throw error;
    }
    step(`${name}'s .exe becomes a package that installs and uninstalls it`);
  }

  assert.deepEqual(problems, []);
  console.log('The window works.');
} finally {
  setProxy(false);
  app.kill();
}

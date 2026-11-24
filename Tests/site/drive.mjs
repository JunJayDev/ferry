// Drives the website's demo in headless Chrome as a visitor would, checks the
// language redirect, the privacy and support pages and every link between
// the pages, and takes pictures of them.
//
//   node Tests/site/drive.mjs <address of the served site> <the built folder> <folder for pictures> [<a build with every link filled in>]
//
// Scripts/site-test.sh builds and serves the site and runs this.
// FERRY_SITE_TEST_BROWSER=webkit runs it in WebKit instead of Chrome.
import { chromium, webkit } from 'playwright-core';
import { mkdirSync, readFileSync } from 'node:fs';
import { pathToFileURL } from 'node:url';

const [base, built, pictures, filled] = process.argv.slice(2);
if (!base || !built || !pictures) {
  console.error('usage: drive.mjs <address> <built folder> <folder for pictures> [<filled build>]');
  process.exit(2);
}
// Every page, in both languages.
const pages = ['', 'privacy/', 'support/', 'zh/', 'zh/privacy/', 'zh/support/'];
mkdirSync(pictures, { recursive: true });
// The installed Chrome, or Playwright's WebKit, which is Safari's engine.
const browser = process.env.FERRY_SITE_TEST_BROWSER === 'webkit'
  ? await webkit.launch()
  : await chromium.launch({ channel: 'chrome', headless: true });
const results = [];
const check = (what, ok, detail = '') => { results.push(ok); console.log(ok ? 'ok  ' : 'FAIL', what, detail); };

async function open(options, address = base) {
  const context = await browser.newContext({ viewport: { width: 1440, height: 1000 }, ...options });
  const page = await context.newPage();
  const problems = [];
  page.on('console', m => { if (m.type() === 'error') problems.push(m.text()); });
  page.on('pageerror', e => problems.push(String(e)));
  await page.goto(address, { waitUntil: 'networkidle' });
  return { context, page, problems };
}

// Where each window of the demo is, and whether it is inside this Mac's screen.
const state = page => page.evaluate(() => Object.fromEntries([...document.querySelectorAll('.win')].map(w => {
  const r = w.getBoundingClientRect(), d = document.getElementById('near-desk').getBoundingClientRect();
  return [w.dataset.win, { here: !w.hidden, front: w.classList.contains('front'),
    inside: r.left >= d.left - 1 && r.right <= d.right + 1 && r.top >= d.top - 1 && r.bottom <= d.bottom + 1,
    x: Math.round(r.left), y: Math.round(r.top) }];
})));
const menu = page => page.evaluate(() => [...document.getElementById('menubar').children].map(item => item.textContent).join(' '));
const away = (page, name) => page.evaluate(n => document.querySelector(`.thumb[data-win="${n}"]`).classList.contains('away'), name);

// 1. An English visitor stays at the root; the demo shows one crossing by itself.
{
  const { context, page, problems } = await open({ locale: 'en-US' });
  check('an English browser stays on /', page.url() === base, page.url());
  check('no window is here at first', !(await state(page)).terminal.here);
  await page.waitForTimeout(1700);
  let s = await state(page);
  check('the terminal comes over by itself and is in front', s.terminal.here && s.terminal.front && s.terminal.inside, JSON.stringify(s.terminal));
  check('the menu bar is the terminal\'s', (await menu(page)).startsWith('Terminal Shell'), await menu(page));

  await page.click('.row[data-win="notes"]');
  await page.waitForTimeout(330);
  const mid = await page.evaluate(() => {
    const w = document.querySelector('.w-notes'), r = w.getBoundingClientRect();
    const from = document.querySelector('.thumb[data-win="notes"]').getBoundingClientRect();
    const rest = parseFloat(w.style.left) + document.getElementById('strait').getBoundingClientRect().left;
    return { sailing: w.classList.contains('sailing'), width: Math.round(r.width), restWidth: w.offsetWidth,
      left: Math.round(r.left), from: Math.round(from.left), rest: Math.round(rest) };
  });
  check('a window on its way is between the two Macs, growing',
    mid.sailing && mid.width < mid.restWidth && mid.left > mid.from && mid.left < mid.rest, JSON.stringify(mid));
  await page.locator('.strait').screenshot({ path: `${pictures}/crossing.png` });
  await page.waitForTimeout(900);
  s = await state(page);
  check('notes lands and takes the front', s.notes.here && s.notes.front && !s.terminal.front && s.notes.inside);
  check('the menu bar is now Notes\'', (await menu(page)).startsWith('Notes File'), await menu(page));
  check('its place on the other Mac is kept empty', await away(page, 'notes'));

  const before = s.terminal;
  const bar = await page.locator('.w-terminal .bar').boundingBox();
  await page.mouse.move(bar.x + 200, bar.y + 10);
  await page.mouse.down();
  await page.mouse.move(bar.x + 150, bar.y + 70, { steps: 8 });
  await page.mouse.up();
  s = await state(page);
  check('dragging the title bar moves the terminal', s.terminal.x === before.x - 50 && s.terminal.y === before.y + 60,
    `${before.x},${before.y} -> ${s.terminal.x},${s.terminal.y}`);
  check('and brings it to the front', s.terminal.front && !s.notes.front);
  await page.mouse.move(bar.x + 150, bar.y + 70);
  await page.mouse.down();
  await page.mouse.move(bar.x + 2000, bar.y - 900, { steps: 6 });
  await page.mouse.up();
  s = await state(page);
  check('it cannot leave this Mac\'s screen', s.terminal.inside, JSON.stringify(s.terminal));

  await page.click('.w-terminal .red');
  await page.waitForTimeout(900);
  s = await state(page);
  check('the red button sends the terminal back', !s.terminal.here && s.notes.front);
  check('it is back in its place on the other Mac', !(await away(page, 'terminal')));
  await page.click('.w-notes .handle');
  await page.waitForTimeout(900);
  check('the bar above a window sends it back', !(await state(page)).notes.here);
  check('the menu bar is Ferry\'s again', (await menu(page)).startsWith('Ferry'), await menu(page));
  await page.click('.row[data-win="calc"]');
  await page.waitForTimeout(1000);
  await page.click('.row[data-win="calc"]');
  await page.waitForTimeout(900);
  check('a row of the list brings over, and sends back', !(await state(page)).calc.here);
  await page.focus('.row[data-win="notes"]');
  await page.keyboard.press('Enter');
  await page.waitForTimeout(1000);
  check('Enter on a row brings its window', (await state(page)).notes.here);

  await page.click('header .lang');
  await page.waitForLoadState('networkidle');
  check('the language link leads to /zh/', page.url() === base + 'zh/', page.url());
  await page.goto(base, { waitUntil: 'networkidle' });
  check('with Chinese chosen, / goes on to /zh/', page.url() === base + 'zh/', page.url());
  await page.click('header .lang');
  await page.waitForLoadState('networkidle');
  check('with English chosen again, / stays', page.url() === base, page.url());
  check('nothing in the console', problems.length === 0, problems.join(' | '));
  await context.close();
}

// 2. A Chinese browser is sent on to /zh/ on its first visit, and keeps the place in the page.
{
  const { context, page } = await open({ locale: 'zh-CN' }, base + '#get');
  check('a Chinese browser goes to /zh/#get', page.url() === base + 'zh/#get', page.url());
  check('the page there is Chinese', (await page.getAttribute('html', 'lang')) === 'zh-Hans');
  await context.close();
}

// 3. The built folder opened as files: the same redirect, and links that lead to pages.
{
  const root = pathToFileURL(built).href.replace(/\/?$/, '/');
  const { context, page } = await open({ locale: 'zh-CN' }, root + 'index.html');
  check('opened as a file, a Chinese browser reaches zh/index.html', page.url() === root + 'zh/index.html', page.url());
  await page.click('header .lang');
  await page.waitForLoadState('load');
  check('and the language link leads back to index.html', page.url() === root + 'index.html', page.url());
  await context.close();
}

// 4. Reduced motion: the terminal is simply here, and nothing moves.
{
  const { context, page } = await open({ locale: 'en-US', reducedMotion: 'reduce' });
  const moving = await page.evaluate(() => document.getAnimations().filter(a => a.playState === 'running').length);
  check('reduced motion: the terminal is here at once, nothing runs', (await state(page)).terminal.here && moving === 0, `${moving} running`);
  await page.click('.row[data-win="calc"]');
  check('reduced motion: a window appears without a crossing',
    (await state(page)).calc.here && !(await page.evaluate(() => document.querySelector('.w-calc').classList.contains('sailing'))));
  await context.close();
}

// 5. A phone: windows stay under the list, nothing scrolls sideways, a tap brings a window.
{
  const { context, page } = await open({ viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: true, locale: 'en-US' }, base + '?over=terminal');
  const fits = await page.evaluate(() => {
    const list = document.querySelector('.picker').getBoundingClientRect(), w = document.querySelector('.w-terminal').getBoundingClientRect();
    return { below: w.top >= list.bottom, sideways: document.documentElement.scrollWidth - innerWidth };
  });
  check('phone: the window sits under the list, no sideways scroll', fits.below && fits.sideways === 0, JSON.stringify(fits));
  await page.tap('.row[data-win="notes"]');
  await page.waitForTimeout(1000);
  check('phone: a tap on the list brings a window', (await state(page)).notes.here);
  await context.close();
}

// 6. The privacy and support pages, and the links between all pages: each
// page is in its language, loads nothing from another site, says nothing in
// the console, and every link to another page of the site leads to one.
// While site.json holds no GitHub address and no email, neither appears.
for (const path of pages) {
  const { context, page, problems } = await open({ locale: 'en-US' }, base + path);
  await page.evaluate(() => localStorage.setItem('ferry-lang', location.pathname.startsWith('/zh/') ? 'zh' : 'en'));
  const outside = [];
  page.on('request', r => { if (!r.url().startsWith(base)) outside.push(r.url()); });
  await page.reload({ waitUntil: 'networkidle' });
  const zh = path.startsWith('zh/');
  check(`/${path}: the page is there, in its language`, page.url() === base + path &&
    (await page.getAttribute('html', 'lang')) === (zh ? 'zh-Hans' : 'en') && (await page.locator('h1').count()) === 1, page.url());
  const links = await page.evaluate(() => [...document.querySelectorAll('a[href]')].map(a => a.href));
  const own = [...new Set(links.filter(href => href.startsWith(base)).map(href => href.split('#')[0]))];
  const broken = [];
  for (const href of own) {
    const status = await page.evaluate(async h => (await fetch(h)).status, href);
    if (status !== 200) broken.push(`${href} ${status}`);
  }
  check(`/${path}: all ${own.length} links within the site lead to a page`, broken.length === 0, broken.join(' | '));
  const lang = zh ? 'zh/' : '';
  const foot = await page.evaluate(() => [...document.querySelectorAll('.foot-links a')].map(a => a.href));
  check(`/${path}: the footer leads to Privacy and Support in its language`,
    foot.includes(base + lang + 'privacy/') && foot.includes(base + lang + 'support/'), foot.join(' '));
  check(`/${path}: no GitHub link and no email while site.json has none`,
    !links.some(href => href.includes('github.com') || href.startsWith('mailto:')), links.filter(h => !h.startsWith(base)).join(' '));
  check(`/${path}: nothing loaded from another site, nothing in the console`,
    outside.length === 0 && problems.length === 0, [...outside, ...problems].join(' | '));
  await context.close();
}
{
  const { context, page } = await open({ locale: 'en-US' }, base + 'support/');
  check('support: says there is nowhere to ask yet', await page.locator('.doc .soon').isVisible());
  await page.click('.foot-links a[href$="privacy/"]');
  await page.waitForLoadState('networkidle');
  check('a click on Privacy in the footer opens /privacy/', page.url() === base + 'privacy/', page.url());
  await page.click('header .lang');
  await page.waitForLoadState('networkidle');
  check('its language link leads to /zh/privacy/', page.url() === base + 'zh/privacy/', page.url());
  await page.goto(base + 'privacy/', { waitUntil: 'networkidle' });
  check('with Chinese chosen, /privacy/ goes on to /zh/privacy/', page.url() === base + 'zh/privacy/', page.url());
  await page.click('header .brand');
  await page.waitForLoadState('networkidle');
  check('the name at the top leads home, in the same language', page.url() === base + 'zh/', page.url());
  await context.close();
}
{
  const { context, page } = await open({ locale: 'zh-CN' }, base + 'support/#x');
  check('a Chinese browser goes from /support/ to /zh/support/', page.url() === base + 'zh/support/#x', page.url());
  await page.click('header .top-nav a[href$="#get"]');
  await page.waitForLoadState('networkidle');
  check('a section link at the top leads to that section of the home page', page.url() === base + 'zh/#get', page.url());
  await context.close();
}
{
  // Opened as files, links between the pages still lead to pages.
  const root = pathToFileURL(built).href.replace(/\/?$/, '/');
  const { context, page } = await open({ locale: 'en-US' }, root + 'privacy/index.html');
  await page.click('.foot-links a[href*="support/"]');
  await page.waitForLoadState('load');
  check('opened as a file, the footer leads to support/index.html', page.url() === root + 'support/index.html', page.url());
  await page.click('header .top-nav a[href*="#how"]');
  await page.waitForLoadState('load');
  check('and a section link at the top to index.html#how', page.url() === root + 'index.html#how', page.url());
  await context.close();
}
// The same site built with every address in site.json filled in: each link
// is there and leads where it should.
if (filled) {
  const read = path => readFileSync(`${filled}/${path}index.html`, 'utf8');
  const home = read(''), support = read('support/'), privacy = read('zh/privacy/');
  const config = JSON.parse(readFileSync(`${filled}/site.json`, 'utf8'));
  const download = config.ferry_download.replace('{version}', config.version);
  check('filled in: the downloads lead to their files, with the version in the address',
    home.includes(`href="${download}"`) && !home.includes('class="soon"'), download);
  check('filled in: the source link and the App Store button are there',
    home.includes(`href="${config.github}">Source on GitHub`) && home.includes(`href="${config.app_store}"`));
  check('filled in: the footer has GitHub and the email',
    home.includes(`href="${config.github}">GitHub`) && home.includes(`href="mailto:${config.contact}"`));
  check('filled in: support leads to the issues, the email and the README',
    support.includes(`href="${config.github}/issues"`) && support.includes(`href="mailto:${config.contact}"`) &&
    support.includes(`href="${config.github}#readme"`) && !support.includes('class="soon"'));
  check('filled in: privacy gives the email', privacy.includes(`href="mailto:${config.contact}"`));
}

// 7. Pictures of the page, for a person to look at. No page may scroll sideways.
for (const shot of [
  { name: 'en-desktop', path: '?over=terminal,notes', width: 1440, height: 900, full: true },
  { name: 'zh-desktop', path: 'zh/?over=terminal,notes', width: 1440, height: 900, full: true },
  { name: 'en-desktop-dark', path: '?over=terminal', width: 1440, height: 900, full: true, dark: true },
  { name: 'en-tablet', path: '?over=terminal,notes', width: 834, height: 1100 },
  { name: 'zh-phone', path: 'zh/?over=terminal', width: 390, height: 844, phone: true },
  { name: 'zh-phone-dark', path: 'zh/?over=terminal#ios', width: 390, height: 844, phone: true, dark: true },
  { name: 'en-phone-foot', path: '?over=terminal#limits', width: 390, height: 844, phone: true },
  { name: 'en-privacy-desktop', path: 'privacy/', width: 1440, height: 900, full: true },
  { name: 'zh-privacy-phone-dark', path: 'zh/privacy/', width: 390, height: 844, phone: true, dark: true, full: true },
  { name: 'en-privacy-tablet', path: 'privacy/', width: 834, height: 1100 },
  { name: 'zh-support-desktop-dark', path: 'zh/support/', width: 1440, height: 900, full: true, dark: true },
  { name: 'en-support-phone', path: 'support/', width: 390, height: 844, phone: true, full: true },
  { name: 'zh-support-tablet', path: 'zh/support/', width: 834, height: 1100 },
  { name: 'zh-privacy-desktop', path: 'zh/privacy/', width: 1440, height: 900 },
  { name: 'en-support-tablet', path: 'support/', width: 834, height: 1100 },
  { name: 'zh-privacy-tablet', path: 'zh/privacy/', width: 834, height: 1100 },
  { name: 'en-support-desktop', path: 'support/', width: 1440, height: 900 },
  { name: 'en-privacy-phone', path: 'privacy/', width: 390, height: 844, phone: true },
  { name: 'zh-support-phone', path: 'zh/support/', width: 390, height: 844, phone: true },
]) {
  const context = await browser.newContext({ viewport: { width: shot.width, height: shot.height }, deviceScaleFactor: 2,
    colorScheme: shot.dark ? 'dark' : 'light', locale: 'en-US', hasTouch: !!shot.phone, isMobile: !!shot.phone,
    reducedMotion: 'reduce' });   // so that a link into the page jumps there instead of scrolling
  const page = await context.newPage();
  // A language is chosen, so that the page asked for is the page shown.
  await page.addInitScript(() => localStorage.setItem('ferry-lang', 'en'));
  await page.goto(base + shot.path, { waitUntil: 'networkidle' });
  await page.screenshot({ path: `${pictures}/${shot.name}.png`, fullPage: !!shot.full });
  const sideways = await page.evaluate(() => document.documentElement.scrollWidth - document.documentElement.clientWidth);
  check(`${shot.name}: no sideways scroll`, sideways === 0, `${sideways}px`);
  await context.close();
}

await browser.close();
const failed = results.filter(ok => !ok).length;
console.log(failed ? `${failed} of ${results.length} checks FAILED` : `all ${results.length} checks passed; pictures in ${pictures}`);
process.exit(failed ? 1 : 0);

// Browser smoke test of the Eventing docs site. `moonx scripts/site.mbtx test` serves the
// built `_site/` with `scripts/serve-site.mbtx --no-watch --port 4174`, gives the origin in
// SITE_ORIGIN and the base path of the tree in SITE_BASE, and runs this file with the pinned Node.
import { chromium, type Page } from 'playwright';

const origin = process.env.SITE_ORIGIN ?? 'http://127.0.0.1:4174';
const base = process.env.SITE_BASE ?? '/eventing/';
const site = `${origin}${base}`;
const overview = `${site}docs/design/overview/`;
const failures: string[] = [];
const check = (ok: boolean, message: string) => {
  if (!ok) failures.push(message);
};

// The server compiles its script before it listens, so wait for the first answer.
async function waitForSite(timeoutMs: number) {
  const end = Date.now() + timeoutMs;
  while (Date.now() < end) {
    try {
      if ((await fetch(site)).ok) return;
    } catch {
      // Not listening yet.
    }
    await new Promise((resolve) => setTimeout(resolve, 500));
  }
  throw new Error(`${site} did not answer in ${timeoutMs} ms`);
}

async function searchFor(page: Page, query: string) {
  await page.fill('#search-input', query);
  await page.waitForSelector('#site-search .search-results:not([hidden]) li', { timeout: 5000 });
}

const pathAndHash = (url: string | URL) => {
  const u = new URL(url);
  return u.pathname + u.hash;
};

await waitForSite(180_000);
// The command in the hero of the landing page.
const installation = 'moon add moonrockz/eventing';

const browser = await chromium.launch();
const errors: string[] = [];
try {
  const page = await browser.newPage();
  page.on('pageerror', (e) => errors.push(`${page.url()}: ${e.message}`));

  await page.goto(site);
  check((await page.title()) === 'Eventing', 'the landing page title is "Eventing"');

  // Landing and branding belong to Eventing, including the API-index adapter.
  check((await page.locator('h1').count()) === 1, 'the landing page has one main heading');
  check(
    (await page.locator('#landing-title').innerText()).includes('Eventing'),
    'the landing headline is present',
  );
  check(
    (await page.locator('.ev-install pre code').innerText()) === installation,
    'installation shows the moon add command',
  );
  const brand = page.locator('.site-header .brand');
  check((await brand.innerText()).trim() === 'Eventing', 'the brand has one accessible project title');
  check((await brand.locator('img').getAttribute('alt')) === '', 'the adjacent header icon is decorative');
  for (const selector of ['.brand img', '.ev-art img']) {
    await page.locator(selector).evaluate((img: HTMLImageElement) => img.decode());
    const src = await page.locator(selector).getAttribute('src');
    check(src?.startsWith(base) === true, selector + ' uses the active tree');
  }
  const favicon = await page.locator('link[rel="icon"]').getAttribute('href');
  check(favicon === base + 'assets/brand/favicon.ico', 'the favicon follows the active tree');
  check((await page.request.get(origin + favicon)).ok(), 'the favicon is served');
  const published = await (await page.request.get(site)).text();
  check(!published.includes('eventing-route://'), 'no compatibility marker reaches published HTML');
  check((await page.request.get(site + 'docs/assets/brand/')).status() === 404, 'brand notes are not documentation pages');

  const apiAction = page.getByRole('link', { name: 'Explore the API', exact: true });
  check((await apiAction.getAttribute('href')) === base + 'api/', 'the API action points to the generated index');
  await apiAction.click();
  check(new URL(page.url()).pathname === base + 'api/', 'the landing API action navigates');

  await page.goto(site);
  const cardLinks = await page
    .locator('.ev-card')
    .evaluateAll((links) => links.map((link) => link.getAttribute('href')!));
  for (const name of ['eventing', 'eventing-sqlite', 'eventing-postgres', 'eventing-jsonl', 'eventing-indexeddb']) {
    check(cardLinks.includes(base + 'docs/packages/' + name + '/'), 'landing links to ' + name);
  }
  for (const name of ['getting-started', 'deciders-and-projections', 'storage-adapters']) {
    check(cardLinks.includes(base + 'docs/guides/' + name + '/'), 'landing links to the guide ' + name);
  }
  const sections = await page.locator('.ev-section .ev-eyebrow').allTextContents();
  check(
    JSON.stringify(sections) === JSON.stringify(['Core architecture', 'Composable modules']),
    'the core architecture comes before the modules',
  );
  for (const href of cardLinks) {
    check((await page.request.get(origin + href)).ok(), 'card target resolves: ' + href);
  }

  // The landing and docs use the shared Smithy palettes, including readable text and controls.
  for (const [theme, palette] of [
    ['light', ['#f9fafb', '#ffffff', '#111827', '#4f46e5']],
    ['dark', ['#0f1014', '#17181f', '#e5e7eb', '#a5b4fc']],
  ] as const) {
    await page.evaluate((t) => localStorage.setItem('site-theme', t), theme);
    for (const route of ['', 'docs/design/overview/']) {
      await page.goto(site + route);
      const tokens = await page.evaluate(() =>
        ['--page-bg', '--surface', '--page-fg', '--accent'].map((name) =>
          getComputedStyle(document.documentElement).getPropertyValue(name).trim().toLowerCase(),
        ),
      );
      check(JSON.stringify(tokens) === JSON.stringify(palette), theme + ' palette applies to ' + route);
      const contrasts = await page.evaluate(
        (selectors) => {
          const rgba = (color: string) => color.match(/[\d.]+/g)!.map(Number);
          const luminance = (color: string) => {
            const linear = rgba(color)
              .slice(0, 3)
              .map((value) => {
                value /= 255;
                return value <= 0.04045 ? value / 12.92 : ((value + 0.055) / 1.055) ** 2.4;
              });
            return linear[0] * 0.2126 + linear[1] * 0.7152 + linear[2] * 0.0722;
          };
          const contrast = (a: string, b: string) => {
            const x = luminance(a),
              y = luminance(b);
            return (Math.max(x, y) + 0.05) / (Math.min(x, y) + 0.05);
          };
          const background = (element: Element): string => {
            const color = getComputedStyle(element).backgroundColor;
            const values = rgba(color);
            if (values.length === 3 || values[3] === 1) return color;
            return element.parentElement ? background(element.parentElement) : 'rgb(255,255,255)';
          };
          return selectors.flatMap((selector) =>
            [...document.querySelectorAll(selector)].map((element) => ({
              selector,
              text: contrast(getComputedStyle(element).color, background(element)),
            })),
          );
        },
        route === ''
          ? [
              '.ev-home h1',
              '.ev-lead',
              '.ev-card p',
              '.ev-card-label',
              '.ev-card-link',
              '.ev-eyebrow',
              '.ev-facts',
              '.ev-install p',
              '.ev-button',
            ]
          : ['.brand', '.docs-article p', '.docs-sidebar a'],
      );
      for (const sample of contrasts) {
        check(
          sample.text >= 4.5,
          theme + ' text contrast ' + sample.selector + ': ' + sample.text.toFixed(2),
        );
      }
      if (route === '') {
        await page.getByRole('link', { name: 'Read the docs', exact: true }).focus();
        await page.keyboard.press('Shift+Tab');
        await page.keyboard.press('Tab');
        const focus = await page.locator(':focus-visible').evaluate((element) => {
          const style = getComputedStyle(element);
          const rgb = (color: string) => color.match(/[\d.]+/g)!.slice(0, 3).map(Number);
          const lum = (color: string) => {
            const values = rgb(color).map((v) => {
              v /= 255;
              return v <= 0.04045 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4;
            });
            return values[0] * 0.2126 + values[1] * 0.7152 + values[2] * 0.0722;
          };
          const a = lum(style.outlineColor),
            b = lum(getComputedStyle(document.body).backgroundColor);
          return {
            width: parseFloat(style.outlineWidth),
            style: style.outlineStyle,
            contrast: (Math.max(a, b) + 0.05) / (Math.min(a, b) + 0.05),
          };
        });
        check(
          focus.width >= 2 && focus.style !== 'none' && focus.contrast >= 3,
          theme + ' keyboard focus is visible',
        );
      }
    }
  }
  await page.evaluate(() => localStorage.removeItem('site-theme'));
  for (const [colorScheme, background] of [
    ['dark', '#0f1014'],
    ['light', '#f9fafb'],
  ] as const) {
    await page.emulateMedia({ colorScheme });
    await page.goto(site);
    const actual = await page.evaluate(() =>
      getComputedStyle(document.documentElement).getPropertyValue('--page-bg').trim().toLowerCase(),
    );
    check(actual === background, 'system theme follows the ' + colorScheme + ' preference');
  }
  await page.emulateMedia({ colorScheme: null });
  await page.goto(site);

  // Search: Enter and a click open the first result, and a query without a match says so.
  await searchFor(page, 'decider');
  const first = await page.locator('.search-results li a').first().getAttribute('href');
  check(first !== null && first.startsWith(base), `the first result for "decider" is below ${base}: ${first}`);
  await page.press('#search-input', 'Enter');
  await page.waitForURL((url) => pathAndHash(url) === first, { timeout: 5000 }).catch(() => {});
  check(pathAndHash(page.url()) === first, `Enter opens the first result ${first}, not ${page.url()}`);
  await page.goto(site);
  await searchFor(page, 'decider');
  await page.locator('.search-results li a').first().click();
  await page.waitForURL((url) => pathAndHash(url) === first, { timeout: 5000 }).catch(() => {});
  check(pathAndHash(page.url()) === first, `a click opens the first result ${first}, not ${page.url()}`);
  await page.goto(site);
  await searchFor(page, 'zzzqqq');
  check((await page.textContent('.search-empty')) === 'No results', 'a query without a match shows "No results"');

  // Theme: the control cycles system, light, dark, and a stored choice paints from the start.
  const toggle = page.locator('.theme-toggle');
  const themes: string[][] = [];
  for (const theme of ['system', 'light', 'dark']) {
    await page
      .waitForSelector(`.theme-toggle[aria-label="Theme: ${theme}"]`, { timeout: 2000 })
      .catch(() => {});
    themes.push([
      (await toggle.getAttribute('aria-label')) ?? '',
      await page.evaluate(() => document.documentElement.dataset.theme ?? 'system'),
    ]);
    await toggle.click();
  }
  check(
    JSON.stringify(themes) ===
      JSON.stringify([
        ['Theme: system', 'system'],
        ['Theme: light', 'light'],
        ['Theme: dark', 'dark'],
      ]),
    `the theme control cycles system, light, dark: ${JSON.stringify(themes)}`,
  );
  await page.evaluate(() => localStorage.setItem('site-theme', 'dark'));
  await page.goto(`${site}docs/`, { waitUntil: 'commit' });
  await page.waitForSelector('link[rel="stylesheet"]', { state: 'attached' });
  check(
    (await page.evaluate(() => document.documentElement.dataset.theme)) === 'dark',
    'a stored dark theme is set before the stylesheet loads',
  );
  await page.evaluate(() => localStorage.removeItem('site-theme'));

  // The Architecture overview: a Mermaid SVG diagram and a layer stack.
  await page.goto(overview);
  check((await page.locator('figure.diagram svg').count()) > 0, 'the Architecture overview has a diagram as an SVG');
  check((await page.locator('figure.layer-stack').count()) > 0, 'the Architecture overview has a layer stack');

  // The feed.
  const feed = await page.request.get(`${site}articles/atom.xml`);
  check(feed.ok(), 'the Atom feed is served');
  const parsed = await page.evaluate(
    (xml) => !new DOMParser().parseFromString(xml, 'application/xml').querySelector('parsererror'),
    await feed.text(),
  );
  check(parsed, 'the Atom feed parses as XML');

  // No horizontal scroll on a phone.
  const phone = await browser.newPage({ viewport: { width: 390, height: 844 } });
  phone.on('pageerror', (e) => errors.push(`${phone.url()}: ${e.message}`));
  for (const path of ['', 'docs/design/overview/']) {
    await phone.goto(`${site}${path}`);
    check(
      await phone.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
      `${base}${path} has no horizontal scroll at 390 px`,
    );
  }
  await phone.close();

  // The copy button of a code block.
  const copyContext = await browser.newContext({ permissions: ['clipboard-read', 'clipboard-write'] });
  const copyPage = await copyContext.newPage();
  copyPage.on('pageerror', (e) => errors.push(`${copyPage.url()}: ${e.message}`));
  await copyPage.goto(`${site}docs/guides/getting-started/`);
  const block = copyPage.locator('.prose .code-block').first();
  const copy = block.locator('.copy-button');
  check((await copy.count()) === 1, 'a code block of the Getting started guide has one copy button');
  if ((await copy.count()) === 1) {
    check((await copy.getAttribute('data-tooltip')) === 'Copy', 'the copy button tooltip says "Copy"');
    const code = (await block.locator('code').innerText()).replace(/\n$/, '');
    await copy.click();
    await copyPage.waitForSelector('.copy-button[data-tooltip="Copied"]', { timeout: 2000 }).catch(() => {});
    check((await copy.getAttribute('data-tooltip')) === 'Copied', 'the tooltip says "Copied" after a click');
    // The clipboard of Windows ends each line with CR LF.
    const copied = (await copyPage.evaluate(() => navigator.clipboard.readText())).replaceAll('\r\n', '\n');
    check(copied === code, 'the copy button puts the text of the code block on the clipboard');
  }
  await copyContext.close();

  // Without JavaScript the landing and docs pages keep their content, sidebar and plain links.
  const plain = await browser.newContext({ javaScriptEnabled: false });
  const plainPage = await plain.newPage();
  await plainPage.goto(site);
  check((await plainPage.locator('#landing-title').count()) === 1, 'without JavaScript the landing content shows');
  check((await plainPage.locator('.ev-art img').count()) === 1, 'without JavaScript the mascot shows');
  check((await plainPage.locator('.ev-card').count()) === 8, 'without JavaScript the cards show');
  check(
    (await plainPage.locator('.ev-install pre code').innerText()) === installation,
    'without JavaScript installation text shows',
  );
  await plainPage.getByRole('link', { name: 'Explore the API', exact: true }).click();
  check(new URL(plainPage.url()).pathname === base + 'api/', 'without JavaScript the API action navigates');
  await plainPage.goto(overview);
  check((await plainPage.locator('.docs-sidebar a').count()) > 0, 'without JavaScript the sidebar has links');
  check((await plainPage.locator('.docs-article h1').count()) === 1, 'without JavaScript the content shows');
  await plainPage.locator('.site-links a', { hasText: 'Articles' }).click();
  check(new URL(plainPage.url()).pathname === `${base}articles/`, 'without JavaScript a main link navigates');
  await plain.close();

  // One API page: the item anchor, a source link, and a search that opens an API item.
  const apiPage = `${site}api/moonrockz/eventing/`;
  await page.goto(apiPage);
  check((await page.locator('[id="EventStoreError"]').count()) === 1, 'the eventing API page has the #EventStoreError anchor');
  check(
    (await page.locator('.api-source a[href^="https://github.com/moonrockz/eventing/blob/"]').count()) > 0,
    'the eventing API page has a source link on GitHub',
  );
  await page.goto(site);
  await searchFor(page, 'EventStoreError');
  await page.press('#search-input', 'Enter');
  const apiItem = `${base}api/moonrockz/eventing/#EventStoreError`;
  await page.waitForURL((url) => pathAndHash(url) === apiItem, { timeout: 5000 }).catch(() => {});
  check(pathAndHash(page.url()) === apiItem, `a search for "EventStoreError" opens ${apiItem}, not ${page.url()}`);

  const apiPhone = await browser.newPage({ viewport: { width: 390, height: 844 } });
  apiPhone.on('pageerror', (e) => errors.push(`${apiPhone.url()}: ${e.message}`));
  await apiPhone.goto(apiPage);
  check(
    await apiPhone.evaluate(() => document.documentElement.scrollWidth <= innerWidth),
    `${base}api/moonrockz/eventing/ has no horizontal scroll at 390 px`,
  );
  await apiPhone.close();

  check(errors.length === 0, `no page errors: ${errors.join('; ')}`);
} finally {
  await browser.close();
}

if (failures.length) {
  for (const f of failures) console.error(`FAIL: ${f}`);
  process.exit(1);
}
console.log('site browser smoke test passed');

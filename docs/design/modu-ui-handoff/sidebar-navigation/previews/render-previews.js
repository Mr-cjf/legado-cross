'use strict';
/*
 * 把 docs/design/modu-ui-handoff/sidebar-navigation/index.html 渲染成 PNG 预览。
 * 只写入 docs/design/modu-ui-handoff/sidebar-navigation/previews/ 下的新文件。
 */
const { pathToFileURL } = require('url');
const fs = require('fs');
const path = require('path');
const { chromium } = require('playwright');

const BASE = path.resolve(__dirname, '..');
const OUT = __dirname;
const URL = pathToFileURL(path.join(BASE, 'index.html')).href;
fs.mkdirSync(OUT, { recursive: true });

const results = [];
let fontReport = null;

async function platformFonts(page) {
  const cdp = await page.context().newCDPSession(page);
  await cdp.send('DOM.enable');
  await cdp.send('CSS.enable');
  const { root } = await cdp.send('DOM.getDocument', { depth: -1 });
  const out = {};
  for (const sel of ['h1', '.hero h2', '.heading p', 'body', '.top b', '.nav-item .label', '.book h3', '.brand strong']) {
    const { nodeId } = await cdp.send('DOM.querySelector', { nodeId: root.nodeId, selector: sel });
    if (!nodeId) { out[sel] = null; continue; }
    const { fonts } = await cdp.send('CSS.getPlatformFontsForNode', { nodeId });
    out[sel] = fonts.map(f => ({ familyName: f.familyName, postScriptName: f.postScriptName, glyphCount: f.glyphCount }));
  }
  await cdp.detach();
  return out;
}

async function readState(page) {
  return page.evaluate(() => {
    const q = s => document.querySelector(s);
    const r = el => { const b = el.getBoundingClientRect(); return { x: Math.round(b.x), y: Math.round(b.y), w: Math.round(b.width), h: Math.round(b.height) }; };
    const fly = q('#flyout');
    return {
      theme: document.documentElement.dataset.theme,
      side: document.documentElement.dataset.side,
      shellOpen: q('.shell').classList.contains('open'),
      h1: q('h1').textContent,
      caption: q('#caption').textContent,
      message: q('#message').textContent,
      sizeText: q('#size').textContent,
      openNav: [...document.querySelectorAll('[data-nav][aria-current="page"]')].map(b => b.dataset.nav),
      expandedNav: [...document.querySelectorAll('[data-nav][aria-expanded="true"]')].map(b => b.dataset.nav),
      activeFilter: [...document.querySelectorAll('.filters [aria-pressed="true"]')].map(b => b.textContent),
      flyoutHidden: fly.hidden,
      flyoutText: fly.hidden ? '' : fly.innerText.replace(/\s+/g, ' ').trim(),
      sidebarRect: r(q('.sidebar')),
      mainRect: r(q('main')),
      flyoutRect: fly.hidden ? null : r(fly),
      coverCount: document.querySelectorAll('.cover').length,
      itemCount: document.querySelectorAll('.item').length,
      pressedDemo: [...document.querySelectorAll('[data-demo][aria-pressed="true"]')].map(b => b.dataset.demo),
      pressedHands: [...document.querySelectorAll('[data-hand][aria-pressed="true"]')].map(b => b.dataset.hand),
      pressedColors: [...document.querySelectorAll('[data-color][aria-pressed="true"]')].map(b => b.dataset.color),
      scrollWidth: document.documentElement.scrollWidth,
    };
  });
}

const scenarios = [
  {
    file: '01-default-light-left-expanded.png',
    notes: '默认加载：亮色主题 + 左手模式；视口 1440 触发桌面断点(min-width:1200px)自动展开侧栏 232px，「书架 · 全部」分组。',
    steps: async () => {},
  },
  {
    file: '02-dark-right-hand.png',
    notes: '点击顶栏主题按钮 + 「右手」：暗色主题、右手模式（侧栏靠右展开 232px），当前页与分组保持不变。',
    steps: async page => {
      await page.locator('header [data-theme-toggle]').click();
      await page.locator('header [data-hand="right"]').click();
    },
  },
  {
    file: '03-demo04-dual-linkage-flyout.png',
    notes: '点击演示 04「双层联动」：一级「书架」保持高亮（绿指示条），悬浮子菜单切到「在读」分组，正文筛选出在读 3 本书；同时展示 01 凹槽与 03 悬浮子菜单。',
    steps: async page => { await page.locator('header [data-demo="4"]').click(); },
  },
  {
    file: '04-demo02-collapsed-rail.png',
    notes: '点击演示 02「页面退让」：侧栏收起到 80px 图标栏，正文左边界从 232px 退回到 80px（按钮为 toggle，再点一次恢复）。',
    steps: async page => { await page.locator('header [data-demo="2"]').click(); },
  },
  {
    file: '05-demo05-hand-switch-right.png',
    notes: '新页面亮色下点击演示 05「按钮换位」：切到右手模式，侧栏与收展按钮移到右侧，顶部工具条「右手」高亮。',
    steps: async page => { await page.locator('header [data-demo="5"]').click(); },
  },
  {
    file: '06-demo06-selection-continuity.png',
    notes: '先切到「发现 · 新书」，再点击演示 06「选中态延续」收起侧栏：提示条保留「发现 · 新书」，再次展开应保持该选中态。',
    steps: async page => {
      await page.locator('[data-nav="discover"]').click();
      await page.locator('.filters [data-group="1"]').click();
      await page.locator('header [data-demo="6"]').click();
    },
  },
  {
    file: '07-profile-navigation-settings.png',
    notes: '点击标题栏「导航设置」进入「我的 · 导航设置」：左右手切换设置项与滑动手势说明。',
    steps: async page => { await page.locator('#preferences').click(); },
  },
  {
    file: '08-profile-appearance-settings.png',
    notes: '在「我的」点击分组「外观」：亮色/暗色主题切换设置项。',
    steps: async page => {
      await page.locator('#preferences').click();
      await page.locator('.filters [data-group="1"]').click();
    },
  },
];

(async () => {
  const browser = await chromium.launch();
  console.log('CHROMIUM ' + browser.version());
  for (const sc of scenarios) {
    const context = await browser.newContext({
      viewport: { width: 1440, height: 900 },
      deviceScaleFactor: 1,
      locale: 'zh-CN',
    });
    const page = await context.newPage();
    const errors = [];
    page.on('pageerror', e => errors.push('pageerror: ' + e.message));
    page.on('console', m => { if (m.type() === 'error') errors.push('console: ' + m.text()); });
    page.on('requestfailed', r => errors.push('requestfailed: ' + r.url() + ' ' + (r.failure() ? r.failure().errorText : '')));
    await page.goto(URL, { waitUntil: 'load' });
    await page.evaluate(() => document.fonts.ready);
    await page.waitForTimeout(400);
    await sc.steps(page);
    await page.waitForTimeout(700);
    const state = await readState(page);
    if (!fontReport) fontReport = await platformFonts(page);
    const file = path.join(OUT, sc.file);
    await page.screenshot({ path: file, type: 'png', fullPage: false });
    const bytes = fs.statSync(file).size;
    results.push({ file, bytes, notes: sc.notes, state, errors });
    console.log('SHOT ' + sc.file + ' bytes=' + bytes + ' | ' + JSON.stringify({
      theme: state.theme, side: state.side, open: state.shellOpen, h1: state.h1,
      filters: state.activeFilter, flyoutHidden: state.flyoutHidden,
      demo: state.pressedDemo, sidebarW: state.sidebarRect.w, mainX: state.mainRect.x,
      errors: errors.length,
    }));
    await context.close();
  }
  console.log('FONTS ' + JSON.stringify(fontReport));
  fs.writeFileSync(path.join(OUT, 'render-report.json'), JSON.stringify({ fontReport, results }, null, 2));
  await browser.close();
})().catch(e => { console.error('RENDER FAILED', e); process.exit(1); });

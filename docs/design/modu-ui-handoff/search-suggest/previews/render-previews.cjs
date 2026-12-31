'use strict';
/**
 * 渲染 docs/design/modu-ui-handoff/search-suggest/index.html 的 PNG 预览。
 *
 * 用法：
 *   NODE_PATH=/usr/local/lib/node_modules/@playwright/mcp/node_modules \
 *     /opt/node/bin/node render-previews.cjs             # 生成 01–15
 *   NODE_PATH=/usr/local/lib/node_modules/@playwright/mcp/node_modules \
 *     /opt/node/bin/node render-previews.cjs --alt-serif # 生成 16–17 字体对照图
 *
 * 说明：只读取 ../index.html，只写本目录（previews/）下的 PNG，不改动任何既有文件。
 * --alt-serif 模式额外注入 --serif:"Noto Serif CJK SC"，仅作对照，不代表原稿渲染。
 */
const { chromium } = require('playwright');
const path = require('path');
const fs = require('fs');

const OUT = __dirname;
const HTML = 'file://' + path.join(__dirname, '..', 'index.html');
const ALT_SERIF = process.argv.includes('--alt-serif');

const report = [];
const errors = [];

async function launchPage(browser, viewport, opts = {}) {
  const ctx = await browser.newContext({
    viewport,
    deviceScaleFactor: opts.dsf || 1,
    isMobile: !!opts.isMobile,
    hasTouch: !!opts.isMobile,
  });
  const page = await ctx.newPage();
  page.on('console', (m) => {
    if (m.type() === 'error') errors.push('[console.error] ' + m.text());
  });
  page.on('pageerror', (e) => errors.push('[pageerror] ' + e.message));
  await page.goto(HTML, { waitUntil: 'load' });
  await page.waitForTimeout(350);
  return { ctx, page };
}

async function shot(page, name, fullPage = false) {
  const file = path.join(OUT, name);
  await page.screenshot({ path: file, fullPage });
  const st = fs.statSync(file);
  report.push({ name, file, bytes: st.size, fullPage, viewport: page.viewportSize() });
  return file;
}

async function desktopShots(browser) {
  const { ctx, page } = await launchPage(browser, { width: 1440, height: 900 });

  // 默认加载态：脚本 preset(states.children[1]) 即「输入中」
  await shot(page, '01-light-default-load.png');

  // 亮色 · 初始
  await page.click('#states button[data-state="initial"]');
  await page.waitForTimeout(400);
  await shot(page, '02-light-initial.png');

  // 亮色 · 空框聚焦 → 最近搜索
  await page.click('.web input');
  await page.waitForTimeout(400);
  await shot(page, '03-light-focus-history.png');

  // 亮色 · 真实输入「山」触发 200ms 防抖后（不预选）
  await page.click('#states button[data-state="initial"]');
  await page.waitForTimeout(200);
  await page.locator('.web input').click();
  await page.waitForTimeout(200);
  await page.locator('.web input').fill('山');
  await page.waitForTimeout(700);
  await shot(page, '04-light-typing-live.png');
  report[report.length - 1].state = await page.evaluate(() => {
    const screen = document.querySelector('.web .screen');
    const rows = screen.querySelectorAll('li.choice');
    return {
      open: screen.classList.contains('open'),
      popupHidden: screen.querySelector('.popup').hidden,
      rowCount: rows.length,
      selectedRows: [...rows].filter((r) => r.getAttribute('aria-selected') === 'true').length,
      labels: [...rows].map((r) => r.querySelector('.label').textContent),
      theme: document.documentElement.dataset.theme,
    };
  });

  // 亮色 · 输入中预设（首行高亮）
  await page.click('#states button[data-state="typing"]');
  await page.waitForTimeout(400);
  await shot(page, '05-light-typing-preset.png');

  // 亮色 · 加载中
  await page.click('#states button[data-state="loading"]');
  await page.waitForTimeout(400);
  await shot(page, '06-light-loading.png');

  // 亮色 · 无匹配
  await page.click('#states button[data-state="empty"]');
  await page.waitForTimeout(400);
  await shot(page, '07-light-empty.png');

  // 亮色 · 已提交
  await page.click('#states button[data-state="results"]');
  await page.waitForTimeout(400);
  await shot(page, '08-light-results.png');

  // 暗色 · 输入中
  await page.click('#themes button[data-theme-choice="dark"]');
  await page.click('#states button[data-state="typing"]');
  await page.waitForTimeout(450);
  await shot(page, '09-dark-typing.png');

  // 暗色 · 真实输入「许」
  await page.click('#states button[data-state="initial"]');
  await page.waitForTimeout(200);
  await page.locator('.web input').click();
  await page.waitForTimeout(200);
  await page.locator('.web input').fill('许');
  await page.waitForTimeout(700);
  await shot(page, '10-dark-typing-live.png');

  // 亮色 · 输入中整页长图
  await page.click('#themes button[data-theme-choice="light"]');
  await page.click('#states button[data-state="typing"]');
  await page.waitForTimeout(450);
  await shot(page, '11-light-typing-fullpage.png', true);

  await ctx.close();
}

async function mobileShots(browser) {
  const { ctx, page } = await launchPage(browser, { width: 430, height: 932 }, { isMobile: true, dsf: 2 });

  await shot(page, '12-mobile430-default-load.png');

  // Flutter 视图 + 输入中
  await page.click('#platforms button[data-view="flutter"]');
  await page.click('#states button[data-state="typing"]');
  await page.waitForTimeout(450);
  await shot(page, '13-mobile430-flutter-typing.png');

  // Flutter 视图真实输入「山」
  await page.click('#states button[data-state="initial"]');
  await page.waitForTimeout(200);
  await page.locator('.phone input').click();
  await page.waitForTimeout(250);
  await page.locator('.phone input').fill('山');
  await page.waitForTimeout(700);
  await shot(page, '14-mobile430-flutter-typing-live.png');

  // 暗色 + Web 视图 + 输入中
  await page.click('#themes button[data-theme-choice="dark"]');
  await page.click('#platforms button[data-view="web"]');
  await page.click('#states button[data-state="typing"]');
  await page.waitForTimeout(450);
  await shot(page, '15-mobile430-dark-web-typing.png');
  report[report.length - 1].state = await page.evaluate(() => {
    const screen = document.querySelector('.web .screen');
    return {
      view: document.querySelector('.stage').dataset.view,
      theme: document.documentElement.dataset.theme,
      platformDisplay: getComputedStyle(document.querySelector('#platforms')).display,
      popupHidden: screen.querySelector('.popup').hidden,
      rows: screen.querySelectorAll('li.choice').length,
      innerWidth: window.innerWidth,
    };
  });

  await ctx.close();
}

async function altSerifShots(browser) {
  const { ctx, page } = await launchPage(browser, { width: 1440, height: 900 });
  await page.addStyleTag({
    content: ':root{--serif:"Noto Serif CJK SC","Noto Serif",serif!important}',
  });
  await page.waitForTimeout(200);

  // 记录注入后实际字体，便于核对
  const cdp = await ctx.newCDPSession(page);
  await cdp.send('DOM.enable');
  await cdp.send('CSS.enable');
  const { root } = await cdp.send('DOM.getDocument');
  const { nodeId } = await cdp.send('DOM.querySelector', { nodeId: root.nodeId, selector: 'h1' });
  const { fonts } = await cdp.send('CSS.getPlatformFontsForNode', { nodeId });
  report.push({ name: '(font check) h1 after injection', fonts: fonts.map((f) => `${f.familyName}(${f.glyphCount})`) });

  await page.click('#states button[data-state="typing"]');
  await page.waitForTimeout(450);
  await shot(page, '16-alt-serif-injected-light-typing.png');

  await page.click('#themes button[data-theme-choice="dark"]');
  await page.click('#states button[data-state="typing"]');
  await page.waitForTimeout(450);
  await shot(page, '17-alt-serif-injected-dark-typing.png');

  await ctx.close();
}

(async () => {
  const browser = await chromium.launch({ headless: true });
  console.log('chromium:', browser.version());
  if (ALT_SERIF) await altSerifShots(browser);
  else {
    await desktopShots(browser);
    await mobileShots(browser);
  }
  await browser.close();
  console.log(JSON.stringify({ altSerif: ALT_SERIF, report, errors }, null, 2));
  if (errors.length) process.exitCode = 2;
})().catch((e) => {
  console.error('FATAL:', e && e.stack ? e.stack : e);
  process.exit(1);
});

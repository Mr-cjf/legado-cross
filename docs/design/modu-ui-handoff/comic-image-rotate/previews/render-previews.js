'use strict';

// 复用本机 Playwright，独立上下文离线打开交互稿。仅写入本目录的五张预览。
const assert = require('node:assert/strict');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const { chromium } = require('playwright');
const url = pathToFileURL(path.resolve(__dirname, '../index.html')).href;
const screens = [[320,568],[360,800],[390,844],[599,850],[600,840],[768,1024],[800,400],
  [1199,800],[1200,800],[1440,900],[1600,900],[1920,1080]];
const shots = [
  ['01-light-0',1440,900,[]],
  ['02-light-90',1440,900,['rotate']],
  ['03-dark-180-right',768,1024,['theme','hand','rotate','rotate']],
  ['04-phone-270-right',360,800,['theme','hand','options','left']],
  ['05-phone-options',360,800,['rotate','options']],
];

async function check(page, angle) {
  await page.evaluate(expected => {
    const q = s => document.querySelector(s);
    const box = s => q(s).getBoundingClientRect();
    const ensure = (ok, name) => { if (!ok) throw Error(`${innerWidth}×${innerHeight} ${expected}° ${name}`); };
    ensure(document.documentElement.scrollWidth <= innerWidth && document.documentElement.scrollHeight <= innerHeight, '页面溢出');
    const line = box('#rotate').top + box('#rotate').height/2;
    for (const el of document.querySelectorAll('header button,footer button')) {
      const r = el.getBoundingClientRect();
      ensure(r.width >= 44 && r.height >= 44 && r.left >= 0 && r.right <= innerWidth, el.id);
      if (el.closest('footer')) ensure(Math.abs(r.top+r.height/2-line) < 1, `底栏换行 ${el.id}`);
    }
    ensure(q('#badge').innerText === `${expected}°` && q('#angle').textContent.includes(`当前 ${expected}°`), '角度');
    ensure(q('#zoom').innerText === '100%', '缩放复位');
    const art = box('.art'), flow = box('#flow');
    ensure(Math.abs(art.width/art.height-(expected%180 ? 430/300 : 300/430)) < .001, '宽高比');
    ensure(art.left >= flow.left && art.right <= flow.right && art.top >= flow.top && art.bottom <= flow.bottom, '四角');
    ensure(q('.art g').getAttribute('transform') === `rotate(${expected})`, '图片方向');
    ensure((box('#rotate').left < box('#options').left) === (document.documentElement.dataset.hand === 'left'), '镜像');
  },angle);
}

async function run(browser) {
  const page = await browser.newPage({locale:'zh-CN',deviceScaleFactor:1,offline:true,reducedMotion:'reduce'});
  const errors = [];
  page.on('pageerror',e => errors.push(e.message));
  page.on('console',m => { if (m.type() === 'error') errors.push(m.text()); });
  page.on('request',r => { if (r.url() !== url) errors.push(r.url()); });
  const click = id => page.locator(`#${id}`).click();
  const resize = async (width,height) => {
    await page.setViewportSize({width,height});
    await page.evaluate(() => new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve()))));
  };
  await page.goto(url);
  for (const [width,height] of screens) {
    await resize(width,height);
    await check(page,0);
    await click('plus');
    for (const angle of [90,180,270,0]) {
      await click('rotate');
      await check(page,angle);
    }
    await click('theme');
    await click('hand');
    await click('options');
    const menu = await page.locator('dialog').boundingBox();
    assert(menu.x >= 0 && menu.y >= 0 && menu.x+menu.width <= width && menu.y+menu.height <= height);
    await click('left');
    await check(page,270);
    await click('options');
    await click('reset');
    await check(page,0);
    console.log(`${width}×${height} 通过`);
  }
  await click('options');
  await click('right');
  await click('next');
  assert.equal(await page.locator('#badge').textContent(),'0°');
  await click('prev');
  await click('options');
  await click('apply');
  assert.equal(await page.locator('#live').textContent(),'已将本章 3 张图片设为 90°');
  await click('next');
  assert.equal(await page.locator('#badge').textContent(),'90°');
  await page.reload();
  await check(page,0);
  await click('rotate');
  await click('options');
  await click('saveDefault');
  await page.reload();
  await check(page,90);
  await click('options');
  await click('reset');
  await click('options');
  await click('saveDefault');
  for (const [name,width,height,actions] of shots) {
    await resize(width,height);
    await page.reload();
    await page.evaluate(() => document.fonts.ready);
    for (const id of actions) await click(id);
    await page.locator('#notice').waitFor({state:'hidden'});
    await page.mouse.move(0,0);
    const png = await page.screenshot({path:path.join(__dirname,`${name}.png`)});
    assert.equal(png.readUInt32BE(16),width);
    assert.equal(png.readUInt32BE(20),height);
    const colors = await page.evaluate(async bytes => {
      const image = await createImageBitmap(new Blob([new Uint8Array(bytes)],{type:'image/png'}));
      const ctx = new OffscreenCanvas(96,96).getContext('2d');
      ctx.drawImage(image,0,0,96,96);
      return new Set(new Uint32Array(ctx.getImageData(0,0,96,96).data.buffer)).size;
    },Array.from(png));
    assert(colors > 100);
    console.log(name,width,height,png.length,'bytes',colors,'种采样色');
  }
  assert.deepEqual(errors,[]);
}

(async () => {
  const browser = await chromium.launch();
  console.log('Chromium',browser.version());
  try { await run(browser); } finally { await browser.close(); }
})();

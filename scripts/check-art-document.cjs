// Focused WebKit checks for the standalone Canvas Document renderer (Resources/ArtDocument.js).
// Run with: NODE_PATH="$(npm root -g)" node scripts/check-art-document.cjs (playwright + WebKit installed).
const fs = require('node:fs')
const path = require('node:path')
const assert = require('node:assert/strict')
const {webkit} = require('playwright')

const source = fs.readFileSync(path.join(__dirname, '../Resources/ArtDocument.js'), 'utf8')
const PNG = 'data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII='

function docHtml(doc, target) {
 const json = JSON.stringify({document: doc, target}).replace(/</g, '\\u003c')
 return '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"></head><body>' +
  '<script type="application/json" id="nekyia-document">' + json + '</script>' +
  '<script>' + source + '</script></body></html>'
}

const sample = {
 v: 1,
 pages: [{id: 'home', name: 'Home', root: {id: 'root', type: 'frame', w: 'fill', fill: '$bg', padding: [40, 32, 40, 32], gap: 24, children: [
  {id: 'title', type: 'text', text: '$title', w: 'fill', fontSize: 70, mobile: {fontSize: 38}},
  {id: 'cta', type: 'instance', component: 'button'}
 ]}}],
 components: {button: {id: 'btn', type: 'frame', layout: 'row', padding: [12, 20, 12, 20], fill: '#222222', children: [
  {id: 'label', type: 'text', text: 'Press', fill: '#ffffff'}
 ]}},
 themes: {light: {bg: '#ffffee'}, dark: {bg: '#141414'}},
 locales: {en: {title: 'Hello!'}, ru: {title: 'Привет!'}}
}

const rich = {
 v: 1,
 pages: [
  {id: 'one', name: 'One', root: {id: 'r1', type: 'frame', fill: '$bg', padding: 20, children: [{id: 't1', type: 'text', text: '$title'}]}},
  {id: 'two', name: 'Two', root: {id: 'r2', type: 'frame', w: 'fill', fill: '$bg', padding: 20, gap: 10, children: [
   {id: 'row', type: 'frame', layout: 'row', gap: 10, w: 'fill', align: 'center', children: [
    {id: 'a', type: 'rect', w: 100, h: 40, fill: '#ff0000'},
    {id: 'b', type: 'rect', w: 'fill', h: 40, fill: '$fg'},
    {id: 'c', type: 'rect', w: 80, h: 40, fill: '#0000ff'}
   ]},
   {id: 'pic', type: 'image', asset: 'img1', w: 120, h: 80, fit: 'contain'},
   {id: 'icon', type: 'path', d: 'M0 0 L24 0 L24 24 Z', viewBox: '0 0 24 24', w: 48, h: 24, fill: '#00ff00'},
   {id: 'free', type: 'frame', layout: 'free', w: 'hug', h: 'hug', padding: [10, 10, 10, 10], fill: '#eeeeee', children: [
    {id: 'chip', type: 'rect', x: 5, y: 5, w: 60, h: 30, fill: '#123456'}
   ]},
   {id: 'col', type: 'frame', w: 'fill', h: 'fill', justify: 'between', padding: 0, children: []}
  ]}}
 ],
 components: {},
 themes: {light: {bg: '#ffffff', fg: '#222222'}, dark: {bg: '#101010', fg: '#eeeeee'}},
 locales: {en: {title: 'Hello'}, ru: {title: 'Привет'}},
 assets: {img1: {type: 'image', src: PNG}, badfont: {type: 'font', family: 'Bad', weight: 400, src: 'data:font/ttf;base64,AAAA'}},
 breakpoint: 600
}

;(async () => {
 const browser = await webkit.launch()
 let currentHtml = ''
 try {
  const page = await browser.newPage({viewport: {width: 1500, height: 1000}})
  const pageErrors = []
  page.on('pageerror', e => pageErrors.push(e.message))
  const requests = []
  await page.route('**/*', route => {
   const url = route.request().url()
   if (url.includes('nekyia.test/doc')) return route.fulfill({status: 200, contentType: 'text/html; charset=utf-8', body: currentHtml})
   requests.push(url)
   return route.abort()
  })
  await page.setContent('<!doctype html><body style="margin:0"></body>')
  await page.evaluate(() => {
   window.reports = []
   addEventListener('message', e => {
    if (e.data && e.data.type === 'nekyia:report') window.reports.push(e.data)
   })
  })

  async function openDoc(doc, target, width, height = 900) {
   currentHtml = docHtml(doc, target)
   await page.evaluate(({width, height}) => {
    window.reports = []
    document.querySelectorAll('iframe').forEach(f => f.remove())
    const f = document.createElement('iframe')
    f.id = 'stage'
    f.style.cssText = `border:0;width:${width}px;height:${height}px;display:block`
    f.src = 'http://nekyia.test/doc?n=' + Math.random()
    document.body.appendChild(f)
   }, {width, height})
   await page.waitForFunction(() => window.reports.length >= 1, null, {timeout: 5000})
   const el = await page.$('#stage')
   const frame = await el.contentFrame()
   await frame.waitForLoadState('load')
   return frame
  }
  const reports = () => page.evaluate(() => window.reports.slice())
  const post = (msg) => page.evaluate(m => document.getElementById('stage').contentWindow.postMessage(m, '*'), msg)
  const resizeFrame = (width) => page.evaluate(w => { document.getElementById('stage').style.width = w + 'px' }, width)

  // 1. Sample at desktop width: theme/locale, component expansion, native layout, report.
  let frame = await openDoc(sample, {page: 'home', width: 1440, theme: 'light', locale: 'en'}, 1440)
  let rep = (await reports())[0]
  assert.deepEqual(rep.target, {page: 'home', width: 1440, theme: 'light', locale: 'en'})
  assert.equal(typeof rep.height, 'number')
  assert.ok(rep.height > 100 && rep.height < 500, 'sample height ' + rep.height)
  assert.deepEqual(rep.issues, [])
  let info = await frame.evaluate(() => {
   const root = document.querySelector('[data-node="root"]')
   const title = document.querySelector('[data-node="title"]')
   const cta = document.querySelector('[data-node="cta"]')
   const label = document.querySelector('[data-node="label"]')
   return {
    innerWidth, rootW: root.getBoundingClientRect().width,
    rootBg: getComputedStyle(root).backgroundColor, rootDisplay: getComputedStyle(root).display,
    titleFont: getComputedStyle(title).fontFamily, titleSize: getComputedStyle(title).fontSize, titleText: title.textContent,
    titleColor: getComputedStyle(title).color,
    ctaTag: cta.tagName, ctaComponent: cta.getAttribute('data-component'),
    ctaW: cta.getBoundingClientRect().width, ctaBg: getComputedStyle(cta).backgroundColor,
    labelText: label.textContent, labelColor: getComputedStyle(label).color,
    labels: document.querySelectorAll('[data-node="label"]').length,
    scripts: document.querySelectorAll('body script').length,
    children: document.body.children.length
   }
  })
  assert.equal(info.innerWidth, 1440)
  assert.equal(Math.round(info.rootW), 1440)
  assert.equal(info.rootBg, 'rgb(255, 255, 238)')
  assert.equal(info.rootDisplay, 'flex')
  assert.equal(info.titleSize, '70px')
  assert.equal(info.titleFont, 'Inter')
  assert.equal(info.titleText, 'Hello!')
  assert.deepEqual(info.titleColor, 'rgb(0, 0, 0)')
  assert.equal(info.ctaComponent, 'button')
  assert.equal(info.ctaBg, 'rgb(34, 34, 34)')
  assert.equal(info.labelText, 'Press')
  assert.equal(info.labelColor, 'rgb(255, 255, 255)')
  assert.equal(info.labels, 1)
  assert.equal(info.children, 1)
  assert.ok(info.ctaW < 200, 'row button hugs content: ' + info.ctaW)

  // 2. Mobile variant at 390: mobile override applies, width = innerWidth.
  frame = await openDoc(sample, {page: 'home', width: 390}, 390)
  rep = (await reports())[0]
  assert.deepEqual(rep.target, {page: 'home', width: 390, theme: 'dark', locale: 'en'})
  assert.deepEqual(rep.issues, [])
  info = await frame.evaluate(() => {
   const root = document.querySelector('[data-node="root"]')
   return {w: root.getBoundingClientRect().width, iw: innerWidth, fs: getComputedStyle(document.querySelector('[data-node="title"]')).fontSize}
  })
  assert.equal(Math.round(info.w), 390)
  assert.equal(info.iw, 390)
  assert.equal(info.fs, '38px')

  // 3. Target message switches page/theme/locale and parent resizes the iframe.
  const richDoc = JSON.parse(JSON.stringify(rich))
  frame = await openDoc(richDoc, {page: 'two', width: 390, theme: 'light', locale: 'en'}, 390)
  let reportsNow = await reports()
  assert.equal(reportsNow.length, 1)
  let r0 = reportsNow[0]
  assert.deepEqual(r0.target, {page: 'two', width: 390, theme: 'light', locale: 'en'})
  // Only the invalid font asset should be reported here.
  assert.deepEqual(r0.issues, [{id: 'badfont', kind: 'missing-resource'}], JSON.stringify(r0.issues))
  info = await frame.evaluate(() => {
   const root = document.querySelector('[data-node="r2"]')
   const row = document.querySelector('[data-node="row"]')
   const b = document.querySelector('[data-node="b"]')
   const free = document.querySelector('[data-node="free"]')
   const chip = document.querySelector('[data-node="chip"]')
   const pic = document.querySelector('[data-node="pic"] img')
   const icon = document.querySelector('[data-node="icon"]')
   const svg = icon.querySelector('svg')
   const p = svg.querySelector('path')
   const col = document.querySelector('[data-node="col"]')
   return {
    bg: getComputedStyle(root).backgroundColor,
    rowDisplay: getComputedStyle(row).display, rowDir: getComputedStyle(row).flexDirection,
    rowW: row.getBoundingClientRect().width, bW: b.getBoundingClientRect().width,
    bBg: getComputedStyle(b).backgroundColor,
    freeW: free.getBoundingClientRect().width, freeH: free.getBoundingClientRect().height,
    chipLeft: chip.getBoundingClientRect().left - free.getBoundingClientRect().left,
    chipTop: chip.getBoundingClientRect().top - free.getBoundingClientRect().top,
    picW: pic.getBoundingClientRect().width, picH: pic.getBoundingClientRect().height, picComplete: pic.complete, picNat: pic.naturalWidth,
    svgNs: svg.namespaceURI, viewBox: svg.getAttribute('viewBox'), d: p.getAttribute('d'), pFill: p.getAttribute('fill'),
    iconW: icon.getBoundingClientRect().width, iconH: icon.getBoundingClientRect().height,
    colH: col.getBoundingClientRect().height
   }
  })
  assert.equal(info.bg, 'rgb(255, 255, 255)')
  assert.equal(info.rowDisplay, 'flex')
  assert.equal(info.rowDir, 'row')
  assert.ok(Math.abs(info.rowW - 350) < 1, 'row width ' + info.rowW)
  assert.ok(Math.abs(info.bW - 150) < 1.5, 'fill row child ' + info.bW)
  assert.equal(info.bBg, 'rgb(34, 34, 34)')
  assert.ok(Math.abs(info.freeW - 85) < 1.5, 'free hug width ' + info.freeW)
  assert.ok(Math.abs(info.freeH - 55) < 1.5, 'free hug height ' + info.freeH)
  assert.ok(Math.abs(info.chipLeft - 15) < 1.5, 'chip left ' + info.chipLeft)
  assert.ok(Math.abs(info.chipTop - 15) < 1.5, 'chip top ' + info.chipTop)
  assert.equal(Math.round(info.picW), 120)
  assert.equal(Math.round(info.picH), 80)
  assert.equal(info.picComplete, true)
  assert.equal(info.picNat, 1)
  assert.equal(info.svgNs, 'http://www.w3.org/2000/svg')
  assert.equal(info.viewBox, '0 0 24 24')
  assert.equal(info.d, 'M0 0 L24 0 L24 24 Z')
  assert.equal(info.pFill, '#00ff00')
  assert.equal(Math.round(info.iconW), 48)
  assert.equal(Math.round(info.iconH), 24)

  const beforeMsg = (await reports()).length
  await post({type: 'nekyia:target', target: {page: 'one', width: 390, theme: 'dark', locale: 'ru'}})
  await page.waitForFunction(n => window.reports.length > n, beforeMsg, {timeout: 5000})
  let last = (await reports()).pop()
  assert.deepEqual(last.target, {page: 'one', width: 390, theme: 'dark', locale: 'ru'})
  info = await frame.evaluate(() => ({
   title: document.querySelector('[data-node="t1"]').textContent,
   bg: getComputedStyle(document.querySelector('[data-node="r1"]')).backgroundColor,
   r2: !!document.querySelector('[data-node="r2"]'),
   lang: document.documentElement.getAttribute('lang')
  }))
  assert.equal(info.title, 'Привет')
  assert.equal(info.bg, 'rgb(16, 16, 16)')
  assert.equal(info.r2, false)
  assert.equal(info.lang, 'ru')

  // check message always reports again.
  const beforeCheck = (await reports()).length
  await post({type: 'nekyia:check'})
  await page.waitForFunction(n => window.reports.length > n, beforeCheck, {timeout: 5000})
  last = (await reports()).pop()
  assert.deepEqual(last.target, {page: 'one', width: 390, theme: 'dark', locale: 'ru'})

  // 4. Malicious / invalid input, overflow diagnostics, never blocking normal renders.
  const hostile = {
   v: 1,
   pages: [{id: 'home', name: 'Home', root: {id: 'root', type: 'frame', w: 'fill', padding: 10, fill: '$bg', children: [
    {id: 'bad', type: 'frame', layout: 'free', w: 300, h: 100, fill: '#eeeeee', children: [
     {id: 'out', type: 'rect', x: 320, y: 0, w: 100, h: 40, fill: '#ff0000'}
    ]},
    {id: 'missingtext', type: 'text', text: '$nope'},
    {id: 'loc', type: 'text', text: '$present', mobile: {id: 'hacked', type: 'rect', children: [], fontSize: 22, text: '$present'}},
    {id: 'noimg', type: 'image', asset: 'nope', w: 50, h: 50},
    {id: 'badimg', type: 'image', asset: 'ext', w: 50, h: 50},
    {id: 'nocta', type: 'instance', component: 'nocomp'},
    {id: 'literal', type: 'text', text: '<img src=x onerror="window.__pwned=1">'},
    {id: 'evil', type: 'rect', w: 50, h: 50, fill: 'red;background:url(http://evil.test/x)'},
    {id: 'cycleA', type: 'instance', component: 'a'},
    {id: 'weird', type: 'script', text: 'alert(1)'},
    {id: 'proto', type: 'text', text: '$polluted', mobile: {layout: 'free'}},
    {id: 'clipped', type: 'text', text: 'one two three four five six seven eight nine ten', w: 80, h: 12, fontSize: 16}
   ]}}],
   components: {
    a: {id: 'ca', type: 'frame', children: [{id: 'cb', type: 'instance', component: 'b'}]},
    b: {id: 'cb2', type: 'frame', children: [{id: 'cc', type: 'instance', component: 'a'}]}
   },
   themes: {light: {bg: '#ffffff'}},
   locales: {en: {present: 'Safe'}},
   assets: {ext: {type: 'image', src: 'https://evil.test/x.png'}}
  }
  hostile['__proto__'] = {polluted: 'yes'}
  hostile.pages[0].root.children[0].children[0]['__proto__'] = {id: 'out'}
  frame = await openDoc(hostile, {page: 'home', width: 390, theme: 'light', locale: 'en'}, 390)
  rep = (await reports())[0]
  const has = (id, kind) => rep.issues.some(i => i.id === id && i.kind === kind)
  assert.ok(has('out', 'overflow'), 'overflow issue: ' + JSON.stringify(rep.issues))
  assert.ok(has('missingtext', 'missing-resource'), 'missing locale')
  assert.ok(has('noimg', 'missing-resource'), 'missing image asset')
  assert.ok(has('badimg', 'missing-resource'), 'external image rejected')
  assert.ok(has('nocta', 'missing-resource'), 'missing component')
  assert.ok(has('cc', 'invalid'), 'component cycle: ' + JSON.stringify(rep.issues))
  assert.ok(has('evil', 'invalid'), 'invalid fill')
  assert.ok(has('weird', 'invalid'), 'unknown node type')
  assert.ok(has('clipped', 'clip'), 'clipped text: ' + JSON.stringify(rep.issues))
  assert.ok(rep.height > 50, 'hostile doc still renders')
  info = await frame.evaluate(() => ({
   ids: Array.from(document.querySelectorAll('[data-node]')).map(n => n.getAttribute('data-node')),
   locText: document.querySelector('[data-node="loc"]').textContent,
   locFont: getComputedStyle(document.querySelector('[data-node="loc"]')).fontSize,
   hacked: !!document.querySelector('[data-node="hacked"]'),
   literal: document.querySelector('[data-node="literal"]').textContent,
   evilBg: getComputedStyle(document.querySelector('[data-node="evil"]')).backgroundColor,
   imgs: document.querySelectorAll('img').length,
   scriptsInBody: document.querySelectorAll('body script').length,
   proto: ({}).polluted,
   protoObj: Object.prototype.polluted,
   pwned: window.__pwned,
   protoText: document.querySelector('[data-node="proto"]').textContent,
   bodyChildren: document.body.children.length
  }))
  assert.ok(info.ids.includes('out'))
  assert.ok(!info.ids.includes('hacked'), 'mobile cannot change id')
  assert.equal(info.locText, 'Safe')
  assert.equal(info.locFont, '22px')
  assert.equal(info.literal, '<img src=x onerror="window.__pwned=1">')
  assert.equal(info.evilBg, 'rgb(0, 0, 0)')
  assert.equal(info.imgs, 0, 'invalid images must not create network elements')
  assert.equal(info.scriptsInBody, 0, 'document body contains only artwork')
  assert.equal(info.proto, undefined)
  assert.equal(info.protoObj, undefined)
  assert.equal(info.pwned, undefined)
  assert.equal(info.protoText, '')
  assert.equal(info.bodyChildren, 1)

  // 5. Resize without explicit target width follows innerWidth and re-reports height.
  const flow = {
   v: 1,
   pages: [{id: 'home', name: 'Home', root: {id: 'root', type: 'frame', w: 'fill', padding: 20, children: [
    {id: 'long', type: 'text', text: Array(40).fill('word').join(' '), w: 'fill', fontSize: 20}
   ]}}]
  }
  frame = await openDoc(flow, {page: 'home'}, 390)
  let first = (await reports())[0]
  assert.equal(first.target.width, 390)
  assert.equal(first.target.theme, null)
  assert.equal(first.target.locale, null)
  assert.deepEqual(first.issues, [])
  await resizeFrame(1440)
  await page.waitForFunction(() => window.reports.some(r => r.target.width === 1440), null, {timeout: 5000})
  const wide = (await reports()).filter(r => r.target.width === 1440).pop()
  assert.ok(wide.height < first.height, `height should shrink on wider viewport: ${first.height} -> ${wide.height}`)
  info = await frame.evaluate(() => ({w: document.querySelector('[data-node="root"]').getBoundingClientRect().width, iw: innerWidth}))
  assert.equal(Math.round(info.w), 1440)
  assert.equal(info.iw, 1440)

  // 6. States: default first, state after mobile, click/keyboard toState, target.state, report state.
  const stateDoc = {
   v: 1, widths: [390, 1440], states: ['closed', 'open'],
   themes: {dark: {bg: '#101010', fg: '#ffffff'}, light: {bg: '#ffffff', fg: '#121212'}},
   locales: {en: {label: 'Show details'}},
   components: {button: {id: 'base', type: 'frame', layout: 'row', padding: [12, 20, 12, 20], radius: 24, fill: '$fg', children: [
    {id: 'label', type: 'text', text: '$label', fill: '$bg'}
   ]}},
   pages: [{id: 'home', name: 'Home', root: {id: 'page', type: 'frame', fill: '$bg', padding: 48, mobile: {padding: 20}, gap: 24, children: [
    {id: 'intro', type: 'text', text: 'Phase Shift', w: 'fill', fontSize: 72, mobile: {fontSize: 42}, fill: '$fg',
     states: {open: {fontSize: 30, opacity: 0.5, id: 'hacked', type: 'rect', children: []}}},
    {id: 'action', type: 'instance', component: 'button', toState: 'open', states: {open: {toState: 'closed'}}},
    {id: 'details', type: 'text', text: '18–19 June', fill: '$fg', hidden: true, states: {open: {hidden: false}}},
    {id: 'toggle', type: 'rect', w: 40, h: 20, fill: '#ff0000', toState: 'open', states: {open: {toState: 'closed', fill: '#00ff00'}}}
   ]}}]
  }
  frame = await openDoc(stateDoc, {page: 'home', width: 390, theme: 'light', locale: 'en'}, 390)
  rep = (await reports())[0]
  assert.deepEqual(rep.target, {page: 'home', width: 390, theme: 'light', locale: 'en', state: 'closed'})
  assert.deepEqual(rep.issues, [])
  info = await frame.evaluate(() => {
   const intro = document.querySelector('[data-node="intro"]')
   return {
    introTag: intro.tagName, introId: intro.getAttribute('data-node'), introSize: getComputedStyle(intro).fontSize, introOp: getComputedStyle(intro).opacity,
    hacked: !!document.querySelector('[data-node="hacked"]'),
    details: !!document.querySelector('[data-node="details"]'),
    actionRole: document.querySelector('[data-node="action"]').getAttribute('role'),
    actionTab: document.querySelector('[data-node="action"]').tabIndex,
    actionCursor: getComputedStyle(document.querySelector('[data-node="action"]')).cursor,
    label: document.querySelector('[data-node="label"]').textContent,
    toggleRole: document.querySelector('[data-node="toggle"]').getAttribute('role')
   }
  })
  assert.equal(info.introTag, 'DIV')
  assert.equal(info.introId, 'intro')
  assert.equal(info.introSize, '42px', 'mobile override applies in default state')
  assert.equal(info.introOp, '1')
  assert.equal(info.hacked, false)
  assert.equal(info.details, false)
  assert.equal(info.actionRole, 'button')
  assert.equal(info.actionTab, 0)
  assert.equal(info.actionCursor, 'pointer')
  assert.equal(info.label, 'Show details')
  assert.equal(info.toggleRole, 'button')

  const countNow = () => page.evaluate(() => window.reports.length)
  async function waitState(from, state) {
   await page.waitForFunction(({from, state}) => window.reports.slice(from).some(r => r.target.state === state), {from, state}, {timeout: 5000})
   return (await reports()).slice(from).filter(r => r.target.state === state).pop()
  }
  let from = await countNow()
  await frame.locator('[data-node="action"]').click()
  let repOpen = await waitState(from, 'open')
  assert.deepEqual(repOpen.target, {page: 'home', width: 390, theme: 'light', locale: 'en', state: 'open'})
  assert.deepEqual(repOpen.issues, [])
  info = await frame.evaluate(() => {
   const intro = document.querySelector('[data-node="intro"]')
   const action = document.querySelector('[data-node="action"]')
   return {
    size: getComputedStyle(intro).fontSize, op: getComputedStyle(intro).opacity, tag: intro.tagName,
    detailsText: document.querySelector('[data-node="details"]')?.textContent || null,
    detailsDisplay: document.querySelector('[data-node="details"]') ? getComputedStyle(document.querySelector('[data-node="details"]')).display : null,
    toggleBg: getComputedStyle(document.querySelector('[data-node="toggle"]')).backgroundColor,
    actionRole: action.getAttribute('role'), actionTab: action.tabIndex,
    hacked: !!document.querySelector('[data-node="hacked"]')
   }
  })
  assert.equal(info.size, '30px', 'state applies after mobile override')
  assert.equal(info.op, '0.5')
  assert.equal(info.tag, 'DIV', 'state cannot change type')
  assert.equal(info.hacked, false, 'state cannot change id')
  assert.equal(info.detailsText, '18–19 June')
  assert.equal(info.detailsDisplay, 'block')
  assert.equal(info.toggleBg, 'rgb(0, 255, 0)')
  assert.equal(info.actionRole, 'button', 'state toState switches click target')

  from = await countNow()
  await frame.locator('[data-node="action"]').focus()
  await page.keyboard.press('Enter')
  let repClosed = await waitState(from, 'closed')
  assert.equal(repClosed.target.state, 'closed')
  assert.equal(await frame.evaluate(() => !!document.querySelector('[data-node="details"]')), false, 'hidden again in closed state')

  from = await countNow()
  await frame.locator('[data-node="toggle"]').focus()
  await page.keyboard.press(' ')
  repOpen = await waitState(from, 'open')
  assert.equal(repOpen.target.state, 'open', 'Space switches state')
  assert.equal(await frame.evaluate(() => getComputedStyle(document.querySelector('[data-node="toggle"]')).backgroundColor), 'rgb(0, 255, 0)')

  from = await countNow()
  await post({type: 'nekyia:target', target: {page: 'home', width: 390, state: 'closed'}})
  repClosed = await waitState(from, 'closed')
  assert.deepEqual(repClosed.target, {page: 'home', width: 390, theme: 'dark', locale: 'en', state: 'closed'})
  assert.equal(await frame.evaluate(() => !!document.querySelector('[data-node="details"]')), false)

  // 7. clip:true clips content (overflow hidden), ignores mobile/state clip patches, and keeps page/height clean.
  const clipDoc = {
   v: 1, states: ['a', 'b'],
   pages: [{id: 'home', name: 'Home', root: {id: 'root', type: 'frame', w: 'fill', padding: 20, fill: '#ffffff', gap: 10, children: [
    {id: 'window', type: 'frame', w: 200, h: 100, clip: true, fill: '#eeeeee', children: [
     {id: 'big', type: 'rect', w: 500, h: 400, fill: '#ff0000'}
    ]},
    {id: 'open', type: 'frame', w: 200, h: 60, fill: '#dddddd', mobile: {clip: true}, states: {b: {clip: true}}, children: [
     {id: 'marker', type: 'rect', w: 100, h: 20, fill: '#00ff00'}
    ]}
   ]}}]
  }
  frame = await openDoc(clipDoc, {page: 'home', width: 390}, 390)
  rep = (await reports())[0]
  assert.equal(rep.target.state, 'a')
  assert.deepEqual(rep.issues, [])
  assert.ok(Math.abs(rep.height - 210) <= 1, 'clipped overflow does not inflate document height: ' + rep.height)
  info = await frame.evaluate(() => {
   const win = document.querySelector('[data-node="window"]')
   const open = document.querySelector('[data-node="open"]')
   const big = document.querySelector('[data-node="big"]')
   return {
    winOverflow: getComputedStyle(win).overflow, winH: win.getBoundingClientRect().height,
    openOverflow: getComputedStyle(open).overflow,
    bigW: big.getBoundingClientRect().width, bigRight: big.getBoundingClientRect().right,
    iw: innerWidth, sw: document.documentElement.scrollWidth
   }
  })
  assert.equal(info.winOverflow, 'hidden')
  assert.equal(info.winH, 100)
  assert.equal(info.openOverflow, 'visible', 'mobile/state cannot override clip')
  assert.equal(info.bigW, 500)
  assert.ok(info.bigRight > 391, 'child box extends beyond the viewport before clipping')
  assert.equal(info.iw, 390)
  assert.ok(info.sw <= 390, 'clipped child creates no horizontal scroll: ' + info.sw)

  // 8. Native alpha masks: rect(radius+opacity), ellipse, path; invalid hidden mask; no mobile/state mask overrides.
  const maskDoc = {
   v: 1, states: ['closed', 'open'],
   pages: [{id: 'home', name: 'Home', root: {id: 'root', type: 'frame', w: 'fill', padding: 20, gap: 20, fill: '#ffffff', children: [
    {id: 'mrect', type: 'frame', layout: 'free', w: 300, h: 200, padding: 10, fill: '#ffffff', children: [
     {id: 'maskR', type: 'rect', mask: true, x: 5, y: 5, w: 100, h: 80, radius: 12, opacity: 0.5, mobile: {mask: false, opacity: 0.4}, states: {open: {mask: false, opacity: 0.25}}},
     {id: 'r1', type: 'rect', x: 20, y: 30, w: 50, h: 50, fill: '#ff0000'},
     {id: 'r2', type: 'text', x: 40, y: 100, w: 120, h: 30, text: 'Masked', toState: 'open', states: {open: {toState: 'closed', text: 'Shown'}}}
    ]},
    {id: 'mell', type: 'frame', layout: 'free', w: 300, h: 120, fill: '#eeeeee', children: [
     {id: 'maskE', type: 'ellipse', mask: true, x: 10, y: 10, w: 100, h: 60, opacity: 0.8},
     {id: 'e1', type: 'rect', x: 0, y: 0, w: 200, h: 100, fill: '#0000ff'}
    ]},
    {id: 'mpath', type: 'frame', layout: 'free', w: 300, h: 160, children: [
     {id: 'maskP', type: 'path', mask: true, x: 10, y: 20, w: 100, h: 50, d: 'M0 0 L10 0 L10 10 Z', viewBox: '0 0 10 10', opacity: 0.75},
     {id: 'p1', type: 'rect', x: 0, y: 0, w: 100, h: 100, fill: '#00ff00'}
    ]},
    {id: 'mbad', type: 'frame', layout: 'free', w: 200, h: 80, children: [
     {id: 'maskHidden', type: 'rect', mask: true, hidden: true, x: 0, y: 0, w: 50, h: 50},
     {id: 'badChild', type: 'rect', x: 10, y: 10, w: 40, h: 40, fill: '#333333'}
    ]}
   ]}}]
  }
  const maskInfo = id => frame.evaluate(hostId => {
   const host = document.querySelector('[data-node="' + hostId + '"]')
   const wrap = host && host.firstElementChild
   if (!wrap || wrap.hasAttribute('data-node')) return {wrap: false}
   const inline = wrap.style.webkitMaskImage || wrap.style.maskImage || ''
   const m = /url\("(data:image\/svg\+xml,[^"]+)"\)/.exec(inline)
   const cs = getComputedStyle(wrap)
   return {
    wrap: true,
    svg: m ? decodeURIComponent(m[1]) : null,
    computed: cs.webkitMaskImage || cs.maskImage || '',
    overflow: cs.overflow, pe: cs.pointerEvents,
    childPE: wrap.firstElementChild ? getComputedStyle(wrap.firstElementChild).pointerEvents : null,
    kids: wrap.children.length,
    kidIds: Array.from(wrap.children).map(k => k.getAttribute('data-node')),
    hostKids: host.children.length
   }
  }, id)
  frame = await openDoc(maskDoc, {page: 'home', width: 390}, 390)
  rep = (await reports())[0]
  assert.equal(rep.target.state, 'closed')
  assert.deepEqual(rep.issues, [{id: 'maskHidden', kind: 'invalid'}], JSON.stringify(rep.issues))
  assert.ok(Math.abs(rep.height - 660) <= 2, 'mask doc height ' + rep.height)
  let m = await maskInfo('mrect')
  assert.equal(m.wrap, true)
  assert.deepEqual(m.kidIds, ['r1', 'r2'])
  assert.equal(m.hostKids, 1, 'mask source is not rendered as content')
  assert.equal(await frame.evaluate(() => !!document.querySelector('[data-node="maskR"]')), false)
  assert.ok(m.svg.includes('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 300 200" preserveAspectRatio="none">'), m.svg)
  assert.ok(m.svg.includes('<rect x="15" y="15" width="100" height="80" rx="12" fill="#fff" fill-opacity="0.4"/>'), 'mobile opacity on mask: ' + m.svg)
  assert.equal(m.overflow, 'hidden')
  assert.equal(m.pe, 'none')
  assert.equal(m.childPE, 'auto')
  assert.ok(m.computed && m.computed !== 'none', 'computed mask applied: ' + m.computed)
  let geo = await frame.evaluate(() => {
   const host = document.querySelector('[data-node="mrect"]').getBoundingClientRect()
   const r1 = document.querySelector('[data-node="r1"]').getBoundingClientRect()
   const wrap = document.querySelector('[data-node="mrect"]').firstElementChild.getBoundingClientRect()
   return {r1Left: r1.left - host.left, r1Top: r1.top - host.top, wrapW: wrap.width, wrapH: wrap.height}
  })
  assert.ok(Math.abs(geo.r1Left - 30) < 1, 'masked child left keeps frame coords: ' + geo.r1Left)
  assert.ok(Math.abs(geo.r1Top - 40) < 1, 'masked child top keeps frame coords: ' + geo.r1Top)
  assert.ok(Math.abs(geo.wrapW - 300) < 1 && Math.abs(geo.wrapH - 200) < 1)

  m = await maskInfo('mell')
  assert.ok(m.svg.includes('viewBox="0 0 300 120"') && m.svg.includes('<ellipse cx="60" cy="40" rx="50" ry="30" fill="#fff" fill-opacity="0.8"/>'), m.svg)
  m = await maskInfo('mpath')
  assert.ok(m.svg.includes('viewBox="0 0 300 160"') && m.svg.includes('<path d="M0 0 L10 0 L10 10 Z" fill="#fff" fill-opacity="0.75" transform="translate(10 20) scale(10 5) translate(0 0)"/>'), m.svg)
  m = await maskInfo('mbad')
  assert.equal(m.wrap, false, 'invalid hidden mask is skipped and siblings render unmasked')
  assert.equal(await frame.evaluate(() => document.querySelector('[data-node="mbad"]').firstElementChild.getAttribute('data-node')), 'badChild')

  // Clicking a masked sibling switches state; state opacity updates mask alpha; mask/mobile/state mask flags stay ignored.
  from = await countNow()
  await frame.locator('[data-node="r2"]').click()
  repOpen = await waitState(from, 'open')
  assert.equal(repOpen.target.state, 'open')
  assert.deepEqual(repOpen.issues, [{id: 'maskHidden', kind: 'invalid'}])
  m = await maskInfo('mrect')
  assert.ok(m.wrap && m.svg.includes('fill-opacity="0.25"'), 'state opacity on mask: ' + (m.svg || 'no wrapper'))
  assert.equal(await frame.evaluate(() => document.querySelector('[data-node="r2"]').textContent), 'Shown')
  assert.equal(await frame.evaluate(() => document.querySelector('[data-node="mbad"]').firstElementChild.getAttribute('data-node')), 'badChild')

  assert.deepEqual(pageErrors, [])
  assert.deepEqual(requests, [], 'no external requests from artwork: ' + requests.join(', '))
  console.log('Canvas Document WebKit OK')
 } finally {
  await browser.close()
 }
})().catch(e => { console.error(e); process.exitCode = 1 })

// Static guard: renderer must never use HTML injection sinks or network/filesystem APIs.
for (const forbidden of ['innerHTML', 'outerHTML', 'insertAdjacentHTML', 'document.write', 'eval(', 'new Function', 'XMLHttpRequest', 'fetch(', 'messageHandlers', 'require(', 'import(']) {
 assert.equal(source.includes(forbidden), false, 'renderer must not reference ' + forbidden)
}

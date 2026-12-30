// Run against the packaged pages with an offline WebKit and a fake native bridge.
// The fixture never starts Homebrew, creates projects or writes app preferences.
const { webkit } = require('playwright')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const resources = path.join(process.argv[2] || 'build/release/NEKYIA.app', 'Contents/Resources')
const agents = Object.entries({
  codex: 'Codex', pi: 'Pi', opencode: 'OpenCode', agy: 'Antigravity', claude: 'Claude Code', cursor: 'Cursor'
}).map(([id, title]) => ({ id, title, installed: false, command: 'test', reason: '' }))

async function load(page, name) {
  await page.goto('about:blank')
  await page.evaluate(() => {
    window.events = []
    const bridge = { postMessage: msg => window.events.push(msg) }
    Object.defineProperty(window, 'webkit', {
      value: { messageHandlers: { overview: bridge, setup: bridge } }, configurable: true
    })
  })
  await page.setContent(fs.readFileSync(path.join(resources, name + '.html'), 'utf8'))
}

async function check(browser, english) {
  const page = await browser.newPage({ viewport: { width: 680, height: 550 }, reducedMotion: 'reduce', offline: true })
  const errors = []
  page.on('pageerror', error => errors.push(String(error)))
  page.setDefaultTimeout(4000)
  const receive = (mode, { busy = false, failed = '', items = agents, status = '', stopping = false } = {}) =>
    page.evaluate(args => window.receive(...args), [mode, english, items, busy, status, failed, stopping])
  const focused = () => page.evaluate(() => document.activeElement.id)
  const enter = () => page.keyboard.press('Enter')
  const escape = () => page.keyboard.press('Escape')
  const last = () => page.evaluate(() => window.events.at(-1))

  // No Homebrew and no CLI. The one shared reason replaces six identical Details actions.
  const reason = english
    ? 'This installer uses Homebrew. You can continue without it and open Settings → Agents later.'
    : 'Для установки здесь нужен Homebrew. Можно продолжить без него и открыть «Настройки» → «Агенты».'
  const unavailable = agents.map(({ command, ...agent }) => ({ ...agent, reason }))
  await load(page, 'Welcome')
  await receive('welcome', { items: unavailable })
  assert.equal(await focused(), 'name')
  await page.keyboard.type('  Nova  ')
  await enter()
  assert.equal(await focused(), 'next')
  assert.equal(await page.locator('#list button').count(), 0)
  assert.equal(await page.innerText('#statusText'), reason)
  assert.match(await page.innerText('#next'), english ? /terminal/ : /терминале/)
  assert(await page.evaluate(() => document.getElementById('next').getBoundingClientRect().bottom <= innerHeight && scrollY === 0))
  await enter()
  assert.deepEqual(await last(), { action: 'finish', target: 'shell', name: 'Nova' })
  // Canceling the native folder picker leaves the same page available.
  await page.click('#more')
  assert.equal(await focused(), 'go-open')
  await escape()
  assert.equal(await focused(), 'next')
  await escape()
  assert.equal(await focused(), 'name')
  assert.equal(await page.inputValue('#name'), '  Nova  ')

  // A CLI installed outside Homebrew works without any update or install.
  const installed = [...unavailable, {id: 'agentastic', title: 'Agentastic', installed: true, reason}]
  await receive('welcome', { items: installed })
  await enter()
  assert.equal(await page.locator('#list li span.found').count(), 1)
  assert.equal(await page.locator('#list button[data-agent="agentastic"]').textContent(), english ? 'Details' : 'Подробнее')
  await receive('welcome', { items: [...installed, {id: 'devin', title: 'Devin', installed: true, reason}] })
  assert.equal(await page.locator('#list li span.found').count(), 2)
  assert(await page.evaluate(() => document.getElementById('next').getBoundingClientRect().bottom <= innerHeight && scrollY === 0))
  assert.match(await page.innerText('#next'), english ? /Open a folder/ : /Открыть папку/)
  await enter()
  assert.deepEqual(await last(), { action: 'finish', target: 'open', name: 'Nova' })
  await page.click('#more')
  await page.click('#go-new')
  assert.equal((await last()).target, 'new')

  await load(page, 'Welcome')
  await receive('welcome')
  await page.click('#begin')
  const install = page.locator('button[data-agent="codex"]')
  await install.click()
  assert.deepEqual(await last(), { action: 'install', id: 'codex' })
  await receive('welcome', { busy: true })
  assert.equal(await focused(), 'cancel')
  assert(await page.isDisabled('#next'))
  assert(await page.isDisabled('#more'))
  await escape()
  await receive('welcome', { busy: true, stopping: true })
  await escape()
  assert.equal(await page.evaluate(() => window.events.filter(e => e.action === 'cancel').length), 1)
  await receive('welcome', { status: english ? 'Canceled' : 'Отменено' })
  assert(await install.evaluate(b => document.activeElement === b))
  await enter()
  await receive('welcome', { busy: true })
  await receive('welcome', { failed: 'codex', status: 'Offline' })
  assert.match(await install.innerText(), english ? /Try again/ : /Повторить/)
  assert(await install.evaluate(b => document.activeElement === b))
  await enter()
  assert.deepEqual(await last(), { action: 'install', id: 'codex' })
  await receive('welcome', { busy: true })
  await receive('welcome', { items: agents.map(a => ({ ...a, installed: a.id === 'codex' })) })
  assert.equal(await focused(), 'next')
  await enter()
  assert.equal((await last()).target, 'open')

  await load(page, 'Welcome')
  await receive('manage', { items: installed })
  assert(await page.isHidden('#more'))
  await enter()
  assert.deepEqual(await last(), { action: 'close' })

  await load(page, 'Welcome')
  await receive('preview')
  await enter()
  await enter()
  assert(await page.isVisible('#hint'))
  await escape()
  await escape()
  await page.click('#skip')
  await page.click('#go-open')
  assert.equal(await page.evaluate(() => window.events.some(e => e.action === 'finish')), false)

  // A web content reload during setup must still expose Cancel.
  await load(page, 'Welcome')
  await receive('welcome', { busy: true })
  assert.equal(await focused(), 'cancel')
  await escape()
  assert.deepEqual(await last(), { action: 'cancel' })

  await load(page, 'Overview')
  const state = { english, name: '', motion: false, mono: true, welcome: false,
    attention: [], projects: [], activity: [], brief: { items: [] } }
  const update = () => page.evaluate(data => window.updateOverview(data), state)
  await update()
  assert(await page.isHidden('#activity'))
  assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth))
  await page.click('[data-key=start-new]')
  assert.equal((await last()).action, 'new')
  const folder = page.locator('[data-key=start-folder]')
  await folder.click()
  assert.equal((await last()).action, 'openFolder')
  await folder.focus()
  await update()
  assert.equal(await page.evaluate(() => document.activeElement.dataset.key), 'start-folder')
  assert.deepEqual(errors, [])
  await page.close()
}

async function main() {
  const browser = await webkit.launch()
  try {
    for (const english of [true, false]) await check(browser, english)
    console.log('Welcome and empty Overview passed in English and Russian')
  } finally {
    await browser.close()
  }
}
main().catch(error => { console.error(error); process.exitCode = 1 })

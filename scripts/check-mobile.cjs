// Exercise the bundled phone UI with a private WebKit profile and an in-memory Mac.
// All requests stay inside Playwright. No station, account or paired phone is used.
const { webkit } = require('playwright')
const assert = require('node:assert/strict')
const path = require('node:path')
const fs = require('node:fs')

const root = path.join(process.argv[2] || 'build/release/NEKYIA.app', 'Contents/Resources/Mobile')
const origin = 'https://phone.invalid'
const csp = fs.readFileSync(path.resolve(__dirname, '../Sources/Desktop/MobileGate.swift'), 'utf8')
  .match(/"Content-Security-Policy":\s*"([^"]+)"/)[1]

async function exercise(browser, locale, width) {
  const context = await browser.newContext({
    locale, isMobile: true, hasTouch: true, viewport: { width, height: 760 }, serviceWorkers: 'block'
  })
  const page = await context.newPage()
  page.setDefaultTimeout(8000)
  const errors = [], writes = [], sends = []
  const projects = [
    { id: 'alpha', name: 'Alpha', place: 'This Mac', remote: false, live: 2, total: 2 },
    { id: 'beta', name: 'Beta', place: 'Server AI', remote: true, live: 1, total: 1 },
    { id: 'rest', name: 'Inactive project', place: 'This Mac', remote: false, live: 0, total: 1 }
  ]
  const agents = [{ id: 'codex', name: 'Codex' }, { id: 'pi', name: 'Pi' }]
  let creation, paired = false, generation = 0, releaseSend
  const gate = new Promise(resolve => { releaseSend = resolve })
  page.on('pageerror', e => errors.push(e.message))
  await context.route('**/*', async route => {
    const req = route.request()
    const url = new URL(req.url())
    try {
      assert.equal(url.origin, origin)
      if (url.pathname !== '/api') {
        const file = url.pathname === '/' ? 'index.html' : url.pathname.slice(1)
        assert.ok(['index.html', 'style.css', 'mobile.js', 'icon.png', 'app.webmanifest'].includes(file))
        return await route.fulfill({ path: path.join(root, file), headers: { 'Content-Security-Policy': csp } })
      }
      assert.equal(req.method(), 'POST')
      const data = req.postDataJSON()
      const respond = fields => route.fulfill({ json: { ...fields, nonce: String(++generation) } })
      if (data.action === 'challenge') return await respond({ paired })
      if (data.action === 'pair') {
        assert.equal(paired, false)
        paired = true
        return await respond({})
      }
      assert.ok(paired && req.headers()['x-signature'])
      assert.equal(data.nonce, String(generation))
      if (data.action === 'send') {
        sends.push(data)
        await gate
        return await respond({})
      }
      if (data.action === 'create') {
        writes.push(data)
        if (writes.length === 1) creation = { request: data.request, status: 'pending' }
        // The Mac received the write but the HTTP reply never reached the phone.
        return await route.abort('failed')
      }
      assert.equal(data.action, 'state')
      if (data.tab === 'projects') {
        return await respond({ projects, create: true, agents, parent: 'Projects', creation })
      }
      const project = projects.find(p => p.id === data.project)
      assert.ok(project)
      const sessions = Array.from({ length: project.total }, (_, i) => ({
        id: 's' + i, name: 'Agent ' + i, live: i < project.live, kind: 'Codex', status: 'Ready'
      }))
      const current = data.id || 's0'
      return await respond({ project: project.name, sessions, current, write: true, canSend: true,
        ticket: project.id + current, rows: [project.name + ' ' + current] })
    } catch (e) {
      errors.push(e.message)
      await route.abort().catch(() => {})
    }
  })
  const el = name => page.locator('#' + name)
  const open = id => page.locator('[data-project="' + id + '"]').tap()
  const expectGrid = text => page.waitForFunction(value => document.querySelector('#grid').textContent === value, text)
  const fits = async () => {
    const overflow = await page.evaluate(() => document.documentElement.scrollWidth - innerWidth)
    assert.ok(overflow <= 1, 'Page extends beyond the viewport')
  }
  try {
    await page.goto(origin)
    await el('code').fill('12345678')
    await el('join').tap()
    await el('projectList').locator('button').first().waitFor()
    assert.equal(await el('projectList').locator('button').count(), 3)
    await fits()
    await el('projectSearch').fill('server')
    assert.equal(await el('projectList').locator('button').count(), 1)
    await el('projectSearch').fill('')
    await open('rest')
    await el('noLive').waitFor()
    assert.ok(!await el('message').isVisible())
    await el('backProjects').tap()
    await open('alpha')
    await expectGrid('Alpha s0')
    await el('message').fill('local draft')
    await el('sessions').selectOption('s1')
    await expectGrid('Alpha s1')
    assert.equal(await el('message').inputValue(), '')
    await el('message').fill('second draft')
    await el('backProjects').tap()
    await open('beta')
    await expectGrid('Beta s0')
    assert.equal(await el('message').inputValue(), '')
    await el('message').fill('server draft')
    await el('backProjects').tap()
    await open('alpha')
    await expectGrid('Alpha s1')
    assert.equal(await el('message').inputValue(), 'second draft')
    await el('sessions').selectOption('s0')
    await expectGrid('Alpha s0')
    assert.equal(await el('message').inputValue(), 'local draft')
    const submitted = page.waitForRequest(r => r.method() === 'POST' && r.postDataJSON().action === 'send')
    await el('submit').tap()
    await submitted
    await el('message').fill('next draft')
    releaseSend()
    await page.waitForFunction(() => !document.querySelector('#submit').disabled)
    assert.deepEqual(sends.map(s => [s.project, s.id, s.text]), [['alpha', 's0', 'local draft']])
    assert.equal(await el('message').inputValue(), 'next draft')
    await el('backProjects').tap()
    await el('newProject').tap()
    await fits()
    await el('projectName').fill('Gamma')
    await el('firstAgent').selectOption('pi')
    const checked = page.waitForRequest(r =>
      r.method() === 'POST' && r.postDataJSON().action === 'state' && writes.length === 1)
    await el('createSubmit').tap()
    await checked
    assert.equal(await el('createSubmit').isDisabled(), true)
    projects.push({ ...projects[0], id: 'gamma', name: 'Gamma', live: 1, total: 1 })
    creation = { ...creation, status: 'done', project: 'gamma' }
    await expectGrid('Gamma s0')
    await el('backProjects').tap()
    await el('newProject').tap()
    await el('projectName').fill('Unknown')
    await el('createSubmit').tap()
    await page.waitForFunction(() => document.querySelector('#createError').textContent.length > 0)
    assert.equal(await el('projectName').inputValue(), 'Unknown')
    await el('backProjects').tap()
    await open('beta')
    await expectGrid('Beta s0')
    assert.equal(await el('message').inputValue(), 'server draft')
    assert.equal(await page.evaluate(() => localStorage.length + sessionStorage.length), 0)
    await page.reload()
    await open('alpha')
    await expectGrid('Alpha s0')
    assert.equal(await el('message').inputValue(), '')
    assert.equal(writes.length, 2)
    assert.notEqual(writes[0].request, writes[1].request)
    assert.deepEqual(writes.map(w => w.name), ['Gamma', 'Unknown'])
    assert.equal(writes[0].agent, 'pi')
    assert.deepEqual(errors, [])
    console.log('Mobile WebKit OK', locale, width, 'drafts, delayed send, inactive projects, dropped acknowledgements, reload')
  } catch (e) {
    if (errors.length) console.error(errors)
    throw e
  } finally {
    releaseSend()
    await context.close()
  }
}

async function main() {
  const browser = await webkit.launch()
  try {
    await exercise(browser, 'en-US', 390)
    await exercise(browser, 'ru-RU', 320)
  } finally {
    await browser.close()
  }
}
main().catch(error => { console.error(error); process.exitCode = 1 })

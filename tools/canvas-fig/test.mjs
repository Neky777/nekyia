import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { test } from 'node:test'
import { fontManager, WEB_FONT_PROVIDER_IDS } from '@open-pencil/core/text'
import { getCanvasKit } from '@open-pencil/core/canvaskit'
import { createCanvasKitRasterCodec, headlessRenderNodes } from '@open-pencil/core/io/formats/raster'
import { parseFigFile } from '@open-pencil/core/io/formats/fig'

globalThis.fetch = async () => { throw new Error('Offline') }
fontManager.setOnlineFontProviders(Object.fromEntries(WEB_FONT_PROVIDER_IDS.map(id => [id, false])))

function run(input) {
  return spawnSync(process.execPath, ['export.mjs'], {
    cwd: import.meta.dirname, input: JSON.stringify(input), timeout: 30000, maxBuffer: 4 * 1024 ** 2
  })
}

const target = { page: 'home', width: 390 }
const frame = (id, children) => ({ id, type: 'frame', children })
const request = children => ({
  title: 'Study', targets: [target],
  document: { v: 1, pages: [{ id: 'home', name: 'Home', root: frame('root', children) }] }
})

test('reopens editable targets with shared and distinct nested masters', async () => {
  const picture = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='
  const face = readFileSync(new URL('assets/InterVariable.ttf', import.meta.resolve('@open-pencil/core/package.json')), 'base64')
  const input = request([
    { id: 'headline', type: 'text', text: '$title', w: 'fill', fontSize: 48, mobile: { fontSize: 24 } },
    { id: 'action', type: 'instance', component: 'button', w: 'fill' },
    { id: 'photo', type: 'image', asset: 'photo', fit: 'contain', w: 64, h: 48 },
    { ...frame('positioned', [{ id: 'dot', type: 'ellipse', w: 10, h: 12, x: 5, y: 6 }]), layout: 'free' }
  ])
  input.targets.push({ ...target, width: 1200 }, { ...target, locale: 'ru', theme: 'light' })
  Object.assign(input.document, {
    assets: {
      photo: { type: 'image', src: 'data:image/png;base64,' + picture },
      face: { type: 'font', family: 'Brand', src: 'data:font/ttf;base64,' + face }
    },
    locales: { ru: { title: 'Привет' }, en: { title: 'Hello' } },
    themes: { light: { fg: '#ff0000' }, dark: { fg: '#111111' } },
    components: {
      button: { ...frame('btn', [
        { id: 'mark', type: 'instance', component: 'icon' },
        { id: 'label', type: 'text', text: '$title', fill: '$fg', fontFamily: 'Brand' },
        { id: 'rule', type: 'rect', w: 'fill', h: 4 }
      ]), layout: 'row', gap: 4, padding: [2, 4, 2, 4] },
      icon: frame('icon', [{ id: 'arrow', type: 'path', w: 20, h: 20, viewBox: '0 0 10 10', d: 'M0 0L10 5L0 10Z' }])
    }
  })
  const result = run(input)
  assert.equal(result.status, 0, result.stderr.toString())
  assert.equal(result.stdout.subarray(0, 2).toString(), 'PK')
  const g = await parseFigFile(result.stdout, { populate: 'all' })
  const children = n => g.getChildren(n.id)
  const [screens, library] = g.getPages()
  const roots = children(screens)
  assert.equal(children(library).length, 3)
  assert.deepEqual(roots.map(n => n.width), [390, 1200, 390])
  assert.equal(roots[2].name, 'Home · 390 px · light · ru')
  assert.deepEqual(roots.map(n => children(n)[0].fontSize), [24, 48, 24])
  const buttons = roots.map(n => children(n)[1])
  assert.equal(buttons[0].componentId, buttons[1].componentId)
  assert.notEqual(buttons[0].componentId, buttons[2].componentId)
  assert.equal(buttons[1].width, 1200)
  assert.equal(buttons[1].layoutMode, 'HORIZONTAL')
  const [icon, label, rule] = children(buttons[2])
  assert.equal(children(children(icon)[0])[0].width, 20)
  assert.equal(label.fontFamily, 'Brand')
  assert.equal(label.text, 'Привет')
  assert.equal(label.fills[0].color.r, 1)
  assert.equal(rule.layoutGrow, 1)
  assert.ok(rule.width > 200)
  assert.equal(children(roots[0])[2].fills[0].imageScaleMode, 'FIT')
  assert.equal(children(children(roots[0])[3])[0].x, 5)
})

test('bad inputs fail without partial files or request data in diagnostics', () => {
  const cycle = request([{ id: 'loop', type: 'instance', component: 'secret' }])
  cycle.document.components = { secret: cycle.document.pages[0].root }
  const mask = { id: 'secret', type: 'rect', mask: true, w: 80, h: 40 }
  const invalid = request([{ ...frame('art', [{ ...mask, states: { open: { hidden: true } } }]),
    layout: 'free', w: 80, h: 40 }])
  invalid.document.states = ['rest', 'open']
  for (const input of [cycle, invalid, request([mask]), request([{ ...mask, mobile: { mask: false } }]),
    request([{ ...frame('secret', []), mobile: { clip: true } }]), { ...request([]), targets: Array(33).fill(target) },
    request([{ id: 'secret', type: 'path', d: 'M0 0" secret', w: 1, h: 1 }]),
    request([{ id: 'secret', type: 'text', text: '$secret' }])]) {
    const result = run(input)
    assert.equal(result.status, 1)
    assert.equal(result.stdout.length, 0)
    assert.match(result.stderr.toString(), /^Canvas export: [^\n]+\n$/)
    assert.doesNotMatch(result.stderr.toString(), /secret/)
  }
})

test('named state frames retain editable masks, clipping and composited opacity', async () => {
  const input = request(['path', 'ellipse', 'rect'].map(type => ({
    ...frame(type, [
      { id: type + 'Mask', type, mask: true, opacity: 0.5, x: 3, y: 4, w: 80, h: 40,
        ...(type === 'rect' && { radius: 12 }),
        ...(type === 'path' && { d: 'M1 1H9V9H1Z', viewBox: '0 0 10 10' }) },
      { id: type + 'Paint', type: 'rect', w: 'fill', h: 'fill', mobile: { opacity: 0.2 }, states: { open: { opacity: 0.8 } } },
      { id: type + 'Label', type: 'text', fontFamily: 'Inter', text: 'A', hidden: true, x: 10, y: 8,
        states: { open: { text: 'B', hidden: false } } }
    ]), layout: 'free', clip: true, w: 120, h: 64, toState: 'open'
  })))
  input.document.pages[0].root.children.push({ id: 'outside', type: 'rect', w: 120, h: 10 })
  input.document.states = ['rest', 'open']
  input.targets.push({ ...target, state: 'open' })
  const result = run(input)
  assert.equal(result.status, 0, result.stderr.toString())
  const g = await parseFigFile(result.stdout, { populate: 'all' })
  const roots = g.getChildren(g.getPages()[0].id)
  assert.deepEqual(roots.map(r => r.name), ['Home · 390 px · rest', 'Home · 390 px · open'])
  const codec = createCanvasKitRasterCodec(await getCanvasKit())
  for (const [index, root] of roots.entries()) {
    const groups = g.getChildren(root.id).slice(0, 3)
    assert.deepEqual(groups.map(n => n.name), ['path', 'ellipse', 'rect'])
    for (const group of groups) {
      const [mask, content] = g.getChildren(group.id)
      assert.equal(content.name, 'Masked layers')
      const [paint, label] = g.getChildren(content.id)
      assert.equal(label.type, 'TEXT')
      assert.equal(label.visible, index === 1)
      assert.equal(label.text, index ? 'B' : 'A')
      if (group.name === 'rect') assert.equal(mask.cornerRadius, 12)
      assert.ok(group.clipsContent && mask.isMask && mask.maskType === 'ALPHA')
      assert.equal(mask.opacity, 0.5)
      if (group.name === 'path') assert.deepEqual([mask.type, mask.x, mask.y, mask.width, mask.height], ['VECTOR', 11, 8, 64, 32])
      assert.ok(Math.abs(paint.opacity - [0.2, 0.8][index]) < 0.001)
    }
    const png = await headlessRenderNodes(g, root.parentId, [root.id], { format: 'PNG' })
    const { width, data } = codec.decode(png)
    const alpha = (x, y) => data[4 * (y * width + x) + 3]
    for (const y of [24, 88, 152]) {
      assert.ok(Math.abs(alpha(44, y) - [26, 102][index]) <= 1)
      assert.equal(alpha(100, y), 0)
    }
    assert.equal(alpha(100, 196), 255) // Outside the masked frames.
  }
})

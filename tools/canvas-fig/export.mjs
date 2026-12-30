// One request per process. Keep library diagnostics and document data off both pipes.
import { readFile } from 'node:fs/promises'
import { createHash } from 'node:crypto'

globalThis.fetch = async () => { throw new Error('Offline') }
for (const method of ['log', 'info', 'debug', 'warn', 'error']) console[method] = () => {}

class ExportError extends Error {}
function check(ok, message) {
  if (!ok) throw new ExportError(message)
}

async function request() {
  const chunks = []
  let length = 0
  for await (const chunk of process.stdin) {
    length += chunk.length
    check(length <= 16 * 1024 ** 2, 'Input exceeds 16 MiB')
    chunks.push(chunk)
  }
  try {
    return JSON.parse(new TextDecoder('utf8', { fatal: true }).decode(Buffer.concat(chunks)))
  } catch {
    throw new ExportError('Expected UTF-8 JSON on stdin')
  }
}

const keyPattern = /^[A-Za-z][A-Za-z0-9_-]{0,63}$/
const reference = /^\$[A-Za-z][A-Za-z0-9_-]{0,63}$/
const isKey = s => typeof s === 'string' && keyPattern.test(s)
const string = (s, max) => typeof s === 'string' && s.length <= max && s.isWellFormed() && !s.includes('\0')
const record = x => x !== null && typeof x === 'object' && !Array.isArray(x)
const inRange = (x, min, max) => Number.isFinite(x) && x >= min && x <= max
const size = v => inRange(v, 0.01, 100000)
const hash = data => createHash('sha256').update(data).digest('hex')
const align = { start: 'MIN', stretch: 'MIN', center: 'CENTER', end: 'MAX', between: 'SPACE_BETWEEN' }

function lookup(table, key, kind) {
  check(isKey(key) && Object.hasOwn(table, key), 'Missing or invalid ' + kind)
  return table[key]
}

function selection(table, key, kind) {
  const name = key === undefined ? Object.keys(table).sort()[0] : key
  const values = name === undefined ? {} : lookup(table, name, kind)
  check(record(values), 'Invalid ' + kind)
  return { name, values }
}

const shared = ['id', 'type', 'name', 'w', 'h', 'x', 'y', 'hidden', 'opacity', 'mobile']
const fields = {
  frame: ['children', 'layout', 'gap', 'padding', 'align', 'justify', 'fill', 'radius', 'clip'],
  instance: ['component'],
  text: ['text', 'fontFamily', 'fontSize', 'weight', 'lineHeight', 'spacing', 'textAlign', 'fill'],
  rect: ['fill', 'radius', 'mask'], ellipse: ['fill', 'mask'], image: ['asset', 'fit', 'radius'],
  path: ['d', 'viewBox', 'fill', 'mask']
}

function nodeStyle(raw, ids, mobile, state, states) {
  check(record(raw) && isKey(raw.id) && !ids.has(raw.id), 'Invalid or duplicate node ID')
  ids.add(raw.id)
  check(typeof raw.type === 'string' && Object.hasOwn(fields, raw.type), 'Unsupported node type')
  check(raw.states === undefined || (record(raw.states) && Object.keys(raw.states).every(k => states.has(k))),
    'Invalid state overrides')
  const patch = state && raw.states && Object.hasOwn(raw.states, state) ? raw.states[state] : undefined
  for (const overrides of [raw.mobile, ...Object.values(raw.states ?? {})]) {
    if (overrides === undefined) continue
    check(record(overrides) && !(raw.mask && overrides.hidden) && !['id', 'type', 'children', 'component', 'mobile', 'states', 'clip', 'mask'].some(k =>
      Object.hasOwn(overrides, k)), 'Invalid mobile or state override')
  }
  const n = { ...raw, ...(mobile ? raw.mobile : {}), ...patch }
  delete n.mobile
  delete n.states
  delete n.toState // Viewer action only. Each requested state has its own frame.
  check(!(raw.mask && raw.hidden), 'Masks cannot be hidden')
  check((n.mask === undefined || typeof n.mask === 'boolean') &&
    (n.clip === undefined || typeof n.clip === 'boolean'), 'Invalid mask or clip')
  check(Object.keys(n).every(k => shared.includes(k) || fields[n.type].includes(k)), 'Unsupported node property')
  check((n.name === undefined || string(n.name, 512)) &&
    (n.hidden === undefined || typeof n.hidden === 'boolean') &&
    (n.opacity === undefined || inRange(n.opacity, 0, 1)) &&
    (n.radius === undefined || inRange(n.radius, 0, 100000)) &&
    [n.x, n.y].every(x => x === undefined || inRange(x, -100000, 100000)), 'Invalid layer style')
  const canHug = ['frame', 'text', 'instance'].includes(n.type)
  check([n.w, n.h].every(v => size(v) || v === 'fill' || (canHug && (v === undefined || v === 'hug'))),
    'Invalid or missing layer dimensions')
  return n
}

function resolve({ document: doc, targets, title }) {
  check(string(title, 512) && record(doc) && doc.v === 1 && Array.isArray(doc.pages), 'Expected Canvas Document v1 and title')
  check(Array.isArray(targets) && targets.length >= 1 && targets.length <= 32, 'Expected 1–32 targets')
  const { themes = {}, locales = {}, assets = {}, components = {}, breakpoint = 600 } = doc
  check([themes, locales, assets, components].every(table => record(table) && Object.keys(table).length <= 256) &&
    doc.pages.length <= 64 && inRange(breakpoint, 0, 100000), 'Invalid document settings')
  const states = doc.states === undefined ? [] : doc.states
  check(Array.isArray(states) && states.length <= 256 && states.every(isKey), 'Invalid document states')
  const stateKeys = new Set(states)
  check(stateKeys.size === states.length, 'Duplicate state key')
  const pages = new Map()
  for (const p of doc.pages) {
    check(record(p) && isKey(p.id) && !pages.has(p.id) && string(p.name, 512) && p.root?.type === 'frame', 'Invalid page')
    pages.set(p.id, p)
  }
  const masters = new Map(), fonts = new Map(), images = new Set()
  // Charge every expanded instance, including repeats, before creating any scene graph copies.
  let count = 0, characters = 0, paths = 0
  const screens = targets.map(t => {
    check(record(t) && Object.keys(t).every(k => ['page', 'width', 'theme', 'locale', 'state'].includes(k)),
      'Invalid target properties')
    check(pages.has(t.page) && Number.isInteger(t.width) && inRange(t.width, 320, 2400), 'Invalid target page or width')
    const page = pages.get(t.page)
    const theme = selection(themes, t.theme, 'theme'), locale = selection(locales, t.locale, 'locale')
    const state = t.state === undefined ? states[0] : t.state
    check(state === undefined || states.includes(state), 'Unknown target state')
    const label = [page.name, t.width + ' px', theme.name, locale.name, state].filter(Boolean).join(' · ')
    const active = new Set()

    function visit(raw, ids, depth) {
      check(++count <= 8000 && depth <= 48, 'Expanded layer count or depth limit exceeded')
      const n = nodeStyle(raw, ids, t.width <= breakpoint, state, stateKeys)
      if (n.fill !== undefined) {
        check(string(n.fill, 65), 'Invalid fill')
        if (reference.test(n.fill)) n.fill = lookup(theme.values, n.fill.slice(1), 'theme color')
        check(string(n.fill, 7) && /^#[0-9a-fA-F]{6}$/.test(n.fill), 'Expected #rrggbb fill')
      }
      if (n.type === 'frame') {
        const { layout = 'column', gap = 0, padding = 0, align = 'start', justify = 'start', children = [] } = n
        const inset = Array.isArray(padding) ? padding : Array(4).fill(padding)
        check(['row', 'column', 'free'].includes(layout) && inRange(gap, 0, 100000) &&
          ['start', 'center', 'end', 'stretch'].includes(align) && ['start', 'center', 'end', 'between'].includes(justify) &&
          inset.length === 4 && inset.every(v => inRange(v, 0, 100000)) && Array.isArray(children), 'Invalid frame layout')
        n.layout = layout
        n.padding = inset
        n.children = children.map((c, i) => {
          const child = visit(c, ids, depth + 1)
          if (child.mask) check(i === 0 && !child.hidden && layout === 'free' && size(n.w) && size(n.h),
            'Mask must be the first visible shape of a fixed-size free frame')
          return child
        })
      } else if (n.type === 'instance') {
        const component = lookup(components, n.component, 'component')
        check(component?.type === 'frame' && !active.has(n.component), 'Invalid or cyclic component')
        active.add(n.component)
        const source = visit(component, new Set(), depth + 1)
        active.delete(n.component)
        // Only actual changes to resolved styles, content or nested masters require a new master.
        n.master = hash(JSON.stringify([n.component, source]))
        if (!masters.has(n.master)) masters.set(n.master, { source, key: n.component, label, width: t.width })
      } else if (n.type === 'text') {
        const { fontFamily = 'Inter', fontSize = 16, weight = 400, lineHeight = 1.25, spacing = 0, textAlign = 'left' } = n
        check(string(n.text, 32768), 'Invalid text')
        if (reference.test(n.text)) n.text = lookup(locale.values, n.text.slice(1), 'localized text')
        check(string(n.text, 32768) && (characters += n.text.length) <= 200000, 'Invalid or excessive text')
        check(string(fontFamily, 128) && fontFamily.trim() && !/[|\x00-\x1f]/.test(fontFamily) &&
          inRange(fontSize, 0.1, 2048) && inRange(weight, 100, 900) && weight % 100 === 0 &&
          inRange(lineHeight, 0.01, 20) && inRange(spacing, -2048, 2048) &&
          ['left', 'center', 'right'].includes(textAlign), 'Unsupported text style or font weight')
        Object.assign(n, { fontFamily, fontSize, weight, lineHeight, spacing, textAlign })
        fonts.set(fontFamily + '|' + weight, n)
      } else if (n.type === 'image') {
        check(lookup(assets, n.asset, 'image')?.type === 'image' &&
          [undefined, 'cover', 'contain'].includes(n.fit), 'Invalid image or fit')
        images.add(n.asset)
      } else if (n.type === 'path') {
        check(string(n.d, 65536) && (paths += n.d.length) <= 500000 &&
          /^[MmLlHhVvCcSsQqTtAaZzEe0-9+.,\s-]+$/.test(n.d), 'Invalid or excessive SVG path')
        if (n.viewBox !== undefined) {
          check(string(n.viewBox, 128), 'Invalid viewBox')
          const box = n.viewBox.trim().split(/[\s,]+/).map(Number)
          check(box.length === 4 && box.every(x => inRange(x, -100000, 100000)) &&
            size(box[2]) && size(box[3]), 'Invalid viewBox')
          n.viewBox = box
        }
      }
      return n
    }
    const root = visit(page.root, new Set(), 0)
    check(root.h !== 'fill', 'Root fill height requires a viewport. Use hug or a pixel height')
    return { ...root, w: t.width, name: label }
  })
  return { title, screens, masters, assets, fonts, images }
}

function decode(src, kind) {
  check(typeof src === 'string', 'Expected embedded ' + kind)
  const comma = src.indexOf(',')
  const header = src.slice(0, comma)
  const formats = kind === 'image' ? ['image/png', 'image/jpeg', 'image/webp'] : ['font/ttf', 'font/otf']
  const format = formats.find(f => header === 'data:' + f + ';base64')
  check(format && src.length > comma + 1, 'Expected embedded base64 ' + kind)
  const bytes = Buffer.from(src.slice(comma + 1), 'base64')
  check(bytes.toString('base64') === src.slice(comma + 1), 'Invalid base64 ' + kind)
  return { bytes, format }
}

async function loadAssets(graph, { assets, fonts, images }) {
  const { imageSize } = await import('image-size')
  const { getCanvasKit } = await import('@open-pencil/core/canvaskit')
  const { fontManager, fontFaceName, WEB_FONT_PROVIDER_IDS } = await import('@open-pencil/core/text')
  fontManager.setOnlineFontProviders(Object.fromEntries(WEB_FONT_PROVIDER_IDS.map(id => [id, false])))
  const { faceLoadKey } = await import('@open-pencil/scene-graph/font-style')
  const ck = await getCanvasKit()
  const hashes = new Map()
  let pixels = 0
  for (const key of images) {
    const { bytes, format } = decode(assets[key].src, 'image')
    const id = hash(bytes)
    hashes.set(key, id)
    if (graph.images.has(id)) continue
    let info
    try { info = imageSize(bytes) } catch {}
    check(info && ['png', 'jpg', 'webp'].includes(info.type) &&
      format === 'image/' + (info.type === 'jpg' ? 'jpeg' : info.type), 'Invalid image format')
    check(inRange(info.width, 1, 8192) && inRange(info.height, 1, 8192) && (pixels += info.width * info.height) <= 24e6,
      'Image dimensions exceed pixel budget')
    const image = ck.MakeImageFromEncoded(bytes)
    check(image, 'Image cannot be decoded')
    image.delete()
    graph.images.set(id, bytes)
  }
  const faces = new Map()
  for (const a of Object.values(assets)) {
    if (a?.type !== 'font') continue
    check(string(a.family, 128) && Number.isInteger(a.weight ?? 400), 'Invalid font asset')
    const key = a.family + '|' + (a.weight ?? 400)
    check(!faces.has(key), 'Duplicate font face')
    faces.set(key, a)
  }
  check(fonts.size <= 48, 'Too many font faces')
  for (const [key, { fontFamily, weight }] of fonts) {
    const asset = faces.get(key)
    let data
    if (asset) {
      const { bytes } = decode(asset.src, 'font')
      check(bytes.length >= 12 && [0x00010000, 0x4f54544f, 0x74727565].includes(bytes.readUInt32BE()),
        'Expected TTF or OTF font data')
      data = Uint8Array.from(bytes).buffer
      const face = ck.Typeface.MakeFreeTypeFaceFromData(data)
      check(face, 'Cannot read embedded font')
      face.delete()
      check(fontFaceName(data), 'Missing font name table')
    } else if (fontFamily === 'Arial') {
      const file = weight >= 600 ? 'Arial Bold.ttf' : 'Arial.ttf'
      data = Uint8Array.from(await readFile('/System/Library/Fonts/Supplemental/' + file)
        .catch(() => { throw new ExportError('Arial unavailable. Supply an embedded font') })).buffer
    } else if (fontFamily === 'Inter') {
      data = await fontManager.loadFont('Inter', faceLoadKey(weight))
      check(data, 'Bundled Inter unavailable')
    } else {
      throw new ExportError('Missing offline font. Supply a TTF or OTF for each requested weight')
    }
    await fontManager.markLoaded(fontFamily, faceLoadKey(weight), data)
  }
  return hashes
}

function paint(hex) {
  if (hex === undefined) return []
  const [r, g, b] = hex.slice(1).match(/../g).map(v => parseInt(v, 16) / 255)
  return [{ type: 'SOLID', color: { r, g, b, a: 1 }, opacity: 1, visible: true }]
}

const px = value => ({ unit: 'PIXELS', value })
const sizing = v => v === 'hug' ? 'HUG' : 'FIXED'
function axisSizes(row, w, h) {
  return { primaryAxisSizing: sizing(row ? w : h), counterAxisSizing: sizing(row ? h : w) }
}

function frameProps(n, w, h) {
  const [paddingTop, paddingRight, paddingBottom, paddingLeft] = n.padding
  const frame = { fills: paint(n.fill), clipsContent: n.clip ?? false }
  if (n.layout === 'free') return frame
  const row = n.layout === 'row'
  return {
    ...frame, layoutMode: row ? 'HORIZONTAL' : 'VERTICAL', ...axisSizes(row, w, h),
    primaryAxisAlign: align[n.justify] ?? 'MIN', counterAxisAlign: align[n.align] ?? 'MIN',
    itemSpacing: n.gap ?? 0, paddingTop, paddingRight, paddingBottom, paddingLeft
  }
}

async function build(model) {
  const { SceneGraph } = await import('@open-pencil/scene-graph')
  const { computeAllLayouts, sizeAutoResizingText } = await import('@open-pencil/core/layout')
  const { measureTextHeadlessly } = await import('@open-pencil/core/io/formats/raster')
  const { createSVGNodes } = await import('@open-pencil/core/io/formats/svg')
  const { default: svgpath } = await import('svgpath')
  const graph = new SceneGraph()
  const images = await loadAssets(graph, model)
  await measureTextHeadlessly()
  const page = graph.getPages()[0]
  graph.updateNode(page.id, { name: model.title || 'Screens' })
  const library = model.masters.size ? graph.addPage('Components') : null

  let segments = 0
  function path(n, parent, props) {
    const parsed = svgpath(n.d)
    check(!parsed.err && parsed.segments.length <= 8192 &&
      parsed.segments.every(([, ...coords]) => coords.every(Number.isFinite)), 'Invalid or complex SVG path')
    parsed.abs().unarc().unshort()
    check((segments += parsed.segments.length) <= 32000 && parsed.segments.every(([, ...coords]) =>
      coords.every(v => inRange(v, -1e6, 1e6))), 'Invalid or complex SVG path')
    const { width, height } = props
    const box = n.viewBox ?? [0, 0, size(n.w) ? n.w : 100, size(n.h) ? n.h : 100]
    const svg = '<svg xmlns="http://www.w3.org/2000/svg" width="' + width + '" height="' + height +
      '" preserveAspectRatio="none" viewBox="' + box.join(' ') + '"><path fill="' + (n.fill ?? '#000000') + '" d="' + parsed.toString() + '"/></svg>'
    const frame = createSVGNodes(graph, parent.id, svg, { transparentFrame: true })
    check(frame, 'SVG path produced no vector')
    const vectors = graph.getChildren(frame.id)
    if (n.mask) {
      // Put the vector itself at the head of the sibling mask run, preserving its viewBox offset.
      const [vector] = vectors
      check(vectors.length === 1 && vector.type === 'VECTOR', 'Expected a single SVG mask vector')
      graph.updateNode(frame.id, { x: props.x, y: props.y })
      graph.reparentNode(vector.id, parent.id)
      graph.deleteNode(frame.id)
      graph.updateNode(vector.id, { name: props.name, opacity: props.opacity, isMask: true, maskType: 'ALPHA' })
      return vector
    }
    graph.updateNode(frame.id, props)
    for (const vector of vectors) {
      graph.updateNode(vector.id, { name: props.name + ' path', horizontalConstraint: 'SCALE', verticalConstraint: 'SCALE' })
    }
    return frame
  }

  function add(n, parent, container, isMaster = false) {
    const master = model.masters.get(n.master)
    const row = container?.layout === 'row'
    const free = container?.layout === 'free'
    const w = n.w ?? master?.source.w ?? 'hug'
    const h = n.h ?? master?.source.h ?? 'hug'
    // Explicit hug keeps the natural cross size even under stretch, as in ArtDocument.
    const [top, right, bottom, left] = free ? container.padding : [0, 0, 0, 0]
    const props = {
      name: n.name ?? master?.source.name ?? n.component ?? n.id, visible: !(n.hidden ?? master?.source.hidden),
      opacity: n.opacity ?? master?.source.opacity ?? 1,
      x: free ? left + (n.x ?? master?.source.x ?? 0) : 0,
      y: free ? top + (n.y ?? master?.source.y ?? 0) : 0,
      width: size(w) ? w : master?.node.width ?? n.viewBox?.[2] ?? (w === 'fill' ? 100 : 1),
      height: size(h) ? h : master?.node.height ?? n.viewBox?.[3] ?? (h === 'fill' ? 100 : 1),
      layoutGrow: container && !free && (row ? w : h) === 'fill' ? 1 : 0,
      layoutAlignSelf: container && !free && (row ? h : w) === 'fill' ? 'STRETCH' : 'AUTO'
    }
    if (free) {
      if (w === 'fill') {
        check(size(container.w) || container.w === 'fill', 'Free frame cannot hug a fill-width child')
        props.width = parent.width - right - props.x
        check(props.width > 0, 'No width available in free frame')
        props.horizontalConstraint = 'STRETCH'
      }
      if (h === 'fill') {
        check(size(container.h) || container.h === 'fill', 'Free frame cannot hug a fill-height child')
        props.height = parent.height - bottom - props.y
        check(props.height > 0, 'No height available in free frame')
        props.verticalConstraint = 'STRETCH'
      }
    }
    if (master) {
      const instance = graph.createInstance(master.node.id, parent.id, {
        ...props, ...axisSizes(master.source.layout === 'row', w, h)
      })
      check(instance, 'Cannot link component instance')
      return instance
    }
    props.cornerRadius = n.radius ?? 0
    if (n.mask) Object.assign(props, { isMask: true, maskType: 'ALPHA' })
    if (n.type === 'path') return path(n, parent, props)
    if (n.type === 'frame') {
      const frame = graph.createNode(isMaster ? 'COMPONENT' : 'FRAME', parent.id, { ...props, ...frameProps(n, w, h) })
      if (n.children[0]?.mask) {
        // Keep the mask and a single paint frame adjacent in Figma even when
        // artwork contains nested SVG frames. All layers remain editable.
        add(n.children[0], frame, n)
        const content = graph.createNode('FRAME', frame.id, {
          name: 'Masked layers', x: 0, y: 0, width: frame.width, height: frame.height,
          fills: [], clipsContent: false, horizontalConstraint: 'STRETCH', verticalConstraint: 'STRETCH'
        })
        for (const child of n.children.slice(1)) add(child, content, n)
      } else {
        for (const child of n.children) add(child, frame, n)
      }
      if (n.layout === 'free' && (w === 'hug' || h === 'hug')) {
        computeAllLayouts(graph, frame.id)
        const items = graph.getChildren(frame.id).filter(c => c.visible)
        graph.updateNode(frame.id, {
          width: w === 'hug' ? Math.max(1, n.padding[1] + Math.max(0, ...items.map(c => c.x + c.width))) : frame.width,
          height: h === 'hug' ? Math.max(1, n.padding[2] + Math.max(0, ...items.map(c => c.y + c.height))) : frame.height
        })
      }
      return frame
    }
    props.fills = paint(n.fill ?? '#000000')
    if (n.type === 'text') {
      const text = graph.createNode('TEXT', parent.id, {
        ...props, text: n.text, fontSize: n.fontSize, fontWeight: n.weight, fontFamily: n.fontFamily,
        textAlignHorizontal: n.textAlign.toUpperCase(), lineHeight: px(n.fontSize * n.lineHeight),
        letterSpacing: px(n.spacing), textAutoResize: w === 'hug' ? 'WIDTH_AND_HEIGHT' : h === 'hug' ? 'HEIGHT' : 'NONE'
      })
      sizeAutoResizingText(graph, text.id)
      if (w === 'hug' && h !== 'hug') graph.updateNode(text.id, { textAutoResize: 'NONE', height: props.height })
      return text
    }
    if (n.type === 'image') {
      props.fills = [{ type: 'IMAGE', imageHash: images.get(n.asset), imageScaleMode: n.fit === 'contain' ? 'FIT' : 'FILL',
        color: { r: 0, g: 0, b: 0, a: 0 }, opacity: 1, visible: true }]
    }
    return graph.createNode(n.type === 'ellipse' ? 'ELLIPSE' : 'RECTANGLE', parent.id, props)
  }

  // Resolution inserted dependencies first. Lay them out before copying their children.
  let y = 0
  for (const master of model.masters.values()) {
    const source = { ...master.source, name: (master.source.name ?? master.key) + ' / ' + master.label }
    // A library page has no auto-layout parent. A fill master needs its own preview box.
    if (source.w === 'fill') source.w = master.width
    if (source.h === 'fill') source.h = 'hug'
    master.node = add(source, library, null, true)
    computeAllLayouts(graph, master.node.id)
    graph.updateNode(master.node.id, { y })
    y += master.node.height + 80
  }
  let x = 0
  for (const screen of model.screens) {
    const node = add(screen, page, null)
    graph.updateNode(node.id, { x })
    x += screen.w + 120
  }
  computeAllLayouts(graph)
  return graph
}

// Match the two trees by position, since the archive assigns fresh GUIDs.
function verify(before, after, screens) {
  const page = after.getPages()[0]
  const frames = page && after.getChildren(page.id)
  check(frames?.length === screens.length && frames.every((frame, i) =>
    frame.type === 'FRAME' && frame.name === screens[i].name), 'Reopened target frame names differ')
  const ids = new Map(), links = []
  function compare(a, b) {
    check(a.type === b.type && a.layoutMode === b.layoutMode && a.visible === b.visible,
      'Reopened layer or layout differs')
    check(a.isMask === b.isMask && (!a.isMask || b.maskType === 'ALPHA'), 'Reopened alpha mask differs')
    if (['FRAME', 'COMPONENT', 'INSTANCE'].includes(a.type)) {
      check(a.clipsContent === b.clipsContent, 'Reopened clip differs')
    }
    check(Math.abs(a.opacity - b.opacity) < 0.00001, 'Reopened opacity differs')
    ids.set(a.id, b.id)
    if (a.type === 'INSTANCE') links.push([a.componentId, b.componentId])
    if (a.type === 'TEXT') {
      check(a.text === b.text && a.fontFamily === b.fontFamily && a.fontWeight === b.fontWeight &&
        a.textAlignHorizontal === b.textAlignHorizontal && Math.abs(a.fontSize - b.fontSize) < 0.01, 'Reopened text differs')
    }
    if (a.layoutMode !== 'NONE') {
      check(a.primaryAxisSizing === b.primaryAxisSizing && a.counterAxisSizing === b.counterAxisSizing &&
        a.primaryAxisAlign === b.primaryAxisAlign && a.counterAxisAlign === b.counterAxisAlign, 'Reopened Auto Layout differs')
    }
    if (a.fills[0]?.type === 'SOLID' && a.type !== 'CANVAS') {
      check(b.fills[0]?.type === 'SOLID' && ['r', 'g', 'b'].every(k =>
        Math.abs(a.fills[0].color[k] - b.fills[0].color[k]) < 0.005), 'Reopened fill differs')
    }
    if (a.type === 'VECTOR') check(b.vectorNetwork?.segments.length, 'Reopened vector missing')
    for (const prop of a.type === 'CANVAS' ? [] : ['width', 'height', 'x', 'y']) {
      check(Math.abs(a[prop] - b[prop]) < 0.05, 'Reopened ' + a.type + ' ' + prop + ' differs')
    }
    if (a.fills[0]?.type === 'IMAGE') {
      const fill = b.fills[0]
      check(fill?.type === 'IMAGE' && after.images.has(fill.imageHash) &&
        (fill.imageScaleMode ?? 'FILL') === a.fills[0].imageScaleMode, 'Reopened image differs')
    }
    walk(before.getChildren(a.id), after.getChildren(b.id))
  }
  function walk(left, right) {
    check(left.length === right.length, 'Reopened layer count differs')
    left.forEach((a, i) => compare(a, right[i]))
  }
  walk(before.getPages(), after.getPages())
  for (const [master, linked] of links) check(linked && ids.get(master) === linked, 'Reopened instance lost its component')
}

let stage = 'reading input'
try {
  const input = await request()
  check(record(input), 'Expected JSON object')
  const model = resolve(input)
  stage = 'loading offline dependencies'
  const { exportFigFile, parseFigFile } = await import('@open-pencil/core/io/formats/fig')
  stage = 'building layout or decoding assets'
  const graph = await build(model)
  stage = 'writing .fig'
  const bytes = await exportFigFile(graph, {
    documentName: model.title, pageId: graph.getPages()[0].id, renderHeadlessThumbnail: true
  })
  check(bytes.length > 0 && bytes.length <= 64 * 1024 ** 2, 'Invalid or oversized .fig')
  stage = 'reopening .fig'
  verify(graph, await parseFigFile(bytes, { populate: 'all' }), model.screens)
  process.stdout.write(bytes)
} catch (error) {
  process.stderr.write('Canvas export: ' + (error instanceof ExportError ? error.message : 'failed while ' + stage) + '\n')
  process.exitCode = 1
}

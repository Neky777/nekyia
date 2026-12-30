// NEKYIA Canvas Document v1 standalone renderer.
// Self-contained IIFE injected after <script type="application/json" id="nekyia-document">.
// No imports, no network, no filesystem bridge. All document values are untrusted data.
(() => {
 'use strict'
 if (window.__nekyiaArtDocumentBooted) return
 try { Object.defineProperty(window, '__nekyiaArtDocumentBooted', {value: true}) } catch (_) { window.__nekyiaArtDocumentBooted = true }

 const KEY_RE = /^[A-Za-z][A-Za-z0-9_-]{0,63}$/
 const REF_RE = /^\$([A-Za-z][A-Za-z0-9_-]{0,63})$/
 const HEX_RE = /^#[0-9a-fA-F]{6}$/
 const IMAGE_SRC_RE = /^data:image\/(?:png|jpeg|webp);base64,[A-Za-z0-9+/]+={0,2}$/
 const FONT_SRC_RE = /^data:font\/(?:ttf|otf);base64,[A-Za-z0-9+/]+={0,2}$/
 const FAMILY_RE = /^[A-Za-z][A-Za-z0-9 _-]{0,63}$/
 const NUMBER_RE = /^[+-]?(?:\d+\.?\d*|\.\d+)(?:e[+-]?\d+)?$/i
 const SVG_NS = 'http://www.w3.org/2000/svg'
 const TYPES = new Set(['frame', 'text', 'rect', 'ellipse', 'image', 'path', 'instance'])
 const LAYOUTS = new Set(['row', 'column', 'free'])
 const ALIGNS = new Set(['start', 'center', 'end', 'stretch'])
 const JUSTIFIES = new Set(['start', 'center', 'end', 'between'])
 const TEXT_ALIGNS = new Set(['left', 'center', 'right'])
 const FITS = new Set(['cover', 'contain'])
 const BASE_KEYS = ['name', 'children', 'component', 'layout', 'gap', 'padding', 'align', 'justify', 'w', 'h', 'x', 'y', 'fill', 'radius', 'opacity', 'text', 'fontFamily', 'fontSize', 'weight', 'lineHeight', 'spacing', 'textAlign', 'asset', 'fit', 'd', 'viewBox', 'hidden', 'toState', 'clip']
 // mobile may change style/content only, never id, type, component, children, mask or clip.
 const MOBILE_KEYS = ['name', 'layout', 'gap', 'padding', 'align', 'justify', 'w', 'h', 'x', 'y', 'fill', 'radius', 'opacity', 'text', 'fontFamily', 'fontSize', 'weight', 'lineHeight', 'spacing', 'textAlign', 'asset', 'fit', 'd', 'viewBox', 'hidden', 'toState']
 // state patches apply after mobile; they are shallow style/content overrides only (never id/type/component/children/mask/clip).
 const STATE_KEYS = MOBILE_KEYS
 const FRAME_STYLE_KEYS = ['layout', 'gap', 'padding', 'align', 'justify', 'fill', 'radius', 'children', 'clip']
 const MASK_D_RE = /^[0-9MmLlHhVvCcSsQqTtAaZzEe+\-.,\s]+$/
 const EMPTY_MAP = new Map()

 const own = (o, k) => Object.prototype.hasOwnProperty.call(o, k)
 const isObj = v => v !== null && typeof v === 'object' && !Array.isArray(v)
 const clamp = (v, a, b) => v < a ? a : v > b ? b : v
 const num = (v, a, b, d) => typeof v === 'number' && isFinite(v) ? clamp(v, a, b) : d
 const sleep = ms => new Promise(r => setTimeout(r, ms))
 const nextFrame = () => new Promise(r => {
  if (typeof requestAnimationFrame === 'function') requestAnimationFrame(() => r())
  else setTimeout(r, 16)
 })

 // ---------- document model (built from untrusted JSON, never trusting keys) ----------
 let doc = null
 let pages = new Map()
 let components = new Map()
 let assets = new Map()
 let themes = new Map()
 let locales = new Map()
 let sortedThemes = []
 let sortedLocales = []
 let stateKeys = []
 let stateSet = new Set()
 let firstPageId = null
 let breakpoint = 600
 let fontPromises = []
 let fontsReady = Promise.resolve()
 let assetIssues = new Map()
 let renderIssues = new Map()
 let runtimeIssues = new Map()
 let rawTarget = {page: undefined, width: undefined, theme: undefined, locale: undefined}
 let currentTarget = null
 let lastSignature = ''
 let initialized = false

 const issueKey = (id, kind) => kind + '\u0000' + id
 function addIssue(map, id, kind) {
  const key = issueKey(id, kind)
  if (!map.has(key) && map.size < 200) map.set(key, {id: String(id), kind: String(kind)})
 }
 const addAssetIssue = (id, kind) => addIssue(assetIssues, id, kind)
 const addRenderIssue = (id, kind) => addIssue(renderIssues, id, kind)
 const addRuntimeIssue = (id, kind) => addIssue(runtimeIssues, id, kind)

 function parseDocument(source) {
  pages = new Map(); components = new Map(); assets = new Map()
  themes = new Map(); locales = new Map(); assetIssues = new Map()
  sortedThemes = []; sortedLocales = []; stateKeys = []; stateSet = new Set(); firstPageId = null; breakpoint = 600
  fontPromises = []
  doc = isObj(source) ? source : null
  if (!doc) { addAssetIssue('', 'invalid'); fontsReady = Promise.resolve(); return }

  breakpoint = num(doc.breakpoint, 0, 100000, 600)
  if (Array.isArray(doc.states)) {
   for (const s of doc.states.slice(0, 64)) {
    if (typeof s === 'string' && KEY_RE.test(s) && !stateSet.has(s)) { stateSet.add(s); stateKeys.push(s) }
   }
  }

  if (Array.isArray(doc.pages)) {
   for (const p of doc.pages.slice(0, 500)) {
    if (!isObj(p) || typeof p.id !== 'string' || !KEY_RE.test(p.id) || pages.has(p.id) || !isObj(p.root)) continue
    pages.set(p.id, p)
   }
  }
  firstPageId = pages.size ? pages.keys().next().value : null
  if (!pages.size) addAssetIssue('', 'invalid')

  if (isObj(doc.components)) {
   for (const key of Object.keys(doc.components).slice(0, 500)) {
    if (!KEY_RE.test(key)) continue
    const c = doc.components[key]
    if (isObj(c)) components.set(key, c)
   }
  }

  if (isObj(doc.assets)) {
   for (const key of Object.keys(doc.assets).slice(0, 500)) {
    if (!KEY_RE.test(key)) continue
    const a = doc.assets[key]
    if (!isObj(a)) continue
    if (a.type === 'image') {
     if (typeof a.src === 'string' && a.src.length <= 30000000 && IMAGE_SRC_RE.test(a.src)) assets.set(key, a.src)
    } else if (a.type === 'font') {
     loadFontAsset(key, a)
    }
   }
  }

  if (isObj(doc.themes)) {
   for (const key of Object.keys(doc.themes).slice(0, 100)) {
    if (!KEY_RE.test(key)) continue
    const t = doc.themes[key]
    if (!isObj(t)) continue
    const colors = new Map()
    for (const ck of Object.keys(t).slice(0, 500)) {
     if (KEY_RE.test(ck) && typeof t[ck] === 'string' && HEX_RE.test(t[ck])) colors.set(ck, t[ck])
    }
    themes.set(key, colors)
   }
  }
  sortedThemes = Array.from(themes.keys()).sort()

  if (isObj(doc.locales)) {
   for (const key of Object.keys(doc.locales).slice(0, 100)) {
    if (!KEY_RE.test(key)) continue
    const l = doc.locales[key]
    if (!isObj(l)) continue
    const strings = new Map()
    for (const lk of Object.keys(l).slice(0, 2000)) {
     if (KEY_RE.test(lk) && typeof l[lk] === 'string') strings.set(lk, l[lk])
    }
    locales.set(key, strings)
   }
  }
  sortedLocales = Array.from(locales.keys()).sort()

  fontsReady = Promise.allSettled(fontPromises).then(() => {
   if (document.fonts && document.fonts.ready) return document.fonts.ready
   return null
  }).catch(() => null)
 }

 function loadFontAsset(key, asset) {
  const family = typeof asset.family === 'string' && FAMILY_RE.test(asset.family) ? asset.family : null
  const weight = typeof asset.weight === 'number' && isFinite(asset.weight) ? clamp(Math.round(asset.weight), 1, 1000) : 400
  const src = typeof asset.src === 'string' && asset.src.length <= 20000000 && FONT_SRC_RE.test(asset.src) ? asset.src : null
  if (!family || !src) { addAssetIssue(key, 'missing-resource'); return }
  let started = false
  try {
   if (typeof FontFace === 'function' && document.fonts && typeof document.fonts.add === 'function') {
    const face = new FontFace(family, 'url("' + src + '")', {weight: String(weight), style: 'normal'})
    started = true
    fontPromises.push(face.load().then(f => {
     try { document.fonts.add(f) } catch (_) { addAssetIssue(key, 'missing-resource') }
    }, () => { addAssetIssue(key, 'missing-resource') }))
   }
  } catch (_) { started = false }
  if (!started) {
   try {
    const style = document.createElement('style')
    document.head.appendChild(style)
    if (!style.sheet) throw new Error('no sheet')
    style.sheet.insertRule('@font-face{font-family:"' + family + '";font-weight:' + weight + ';font-style:normal;src:url("' + src + '")}', 0)
   } catch (_) { addAssetIssue(key, 'missing-resource') }
  }
 }

 // ---------- validation helpers ----------
 function baseView(node, isMobile, stateKey) {
  const view = Object.create(null)
  for (const k of BASE_KEYS) if (own(node, k)) view[k] = node[k]
  if (isMobile && isObj(node.mobile)) {
   const m = node.mobile
   for (const k of MOBILE_KEYS) if (own(m, k)) view[k] = m[k]
  }
  if (stateKey && isObj(node.states) && own(node.states, stateKey) && isObj(node.states[stateKey])) {
   const st = node.states[stateKey]
   for (const k of STATE_KEYS) if (own(st, k)) view[k] = st[k]
  }
  return view
 }

 // Mask source (first child of a sized free frame): SVG alpha mask data URL.
 function buildMaskSpec(first, ctx, pad, frameW, frameH) {
  const mid = typeof first.id === 'string' && KEY_RE.test(first.id) ? first.id : ''
  const mtype = own(first, 'type') ? first.type : null
  const mv = baseView(first, ctx.isMobile, ctx.stateKey)
  if (mv.hidden === true) { addRenderIssue(mid, 'invalid'); return {invalid: true} }
  if (mtype !== 'rect' && mtype !== 'ellipse' && mtype !== 'path') { addRenderIssue(mid, 'invalid'); return {invalid: true} }
  const x = num(mv.x, -100000, 100000, 0)
  const y = num(mv.y, -100000, 100000, 0)
  const left = pad[3] + x
  const top = pad[0] + y
  let wm, hm
  if (typeof mv.w === 'number' && isFinite(mv.w) && mv.w > 0) wm = clamp(mv.w, 0, 1000000)
  else if (mv.w === 'fill') wm = frameW - (pad[3] + x) - pad[1]
  else { addRenderIssue(mid, 'invalid'); return {invalid: true} }
  if (typeof mv.h === 'number' && isFinite(mv.h) && mv.h > 0) hm = clamp(mv.h, 0, 1000000)
  else if (mv.h === 'fill') hm = frameH - (pad[0] + y) - pad[2]
  else { addRenderIssue(mid, 'invalid'); return {invalid: true} }
  if (!(wm > 0) || !(hm > 0)) { addRenderIssue(mid, 'invalid'); return {invalid: true} }
  const op = num(mv.opacity, 0, 1, 1)
  let shape
  if (mtype === 'rect') {
   const radius = num(mv.radius, 0, 1000000, 0)
   shape = '<rect x="' + left + '" y="' + top + '" width="' + wm + '" height="' + hm + '"' + (radius > 0 ? ' rx="' + radius + '"' : '') + ' fill="#fff" fill-opacity="' + op + '"/>'
  } else if (mtype === 'ellipse') {
   shape = '<ellipse cx="' + (left + wm / 2) + '" cy="' + (top + hm / 2) + '" rx="' + (wm / 2) + '" ry="' + (hm / 2) + '" fill="#fff" fill-opacity="' + op + '"/>'
  } else {
   const d = typeof mv.d === 'string' && mv.d.length > 0 && mv.d.length <= 500000 && MASK_D_RE.test(mv.d) ? mv.d : null
   if (!d) { addRenderIssue(mid, 'invalid'); return {invalid: true} }
   const vb = parseViewBox(mv.viewBox, wm, hm).split(' ').map(Number)
   const sx = wm / vb[2], sy = hm / vb[3]
   shape = '<path d="' + d + '" fill="#fff" fill-opacity="' + op + '" transform="translate(' + left + ' ' + top + ') scale(' + sx + ' ' + sy + ') translate(' + (-vb[0]) + ' ' + (-vb[1]) + ')"/>'
  }
  const svg = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 ' + frameW + ' ' + frameH + '" preserveAspectRatio="none">' + shape + '</svg>'
  return {invalid: false, url: 'data:image/svg+xml,' + encodeURIComponent(svg)}
 }

 function setDocumentState(next) {
  if (!stateSet.has(next)) return
  if (currentTarget && currentTarget.state === next) return
  rawTarget = {page: rawTarget.page, width: rawTarget.width, theme: rawTarget.theme, locale: rawTarget.locale, state: next}
  requestUpdate({rerender: true, force: true})
 }

 // toState switches the document state on click or keyboard (Enter/Space) in the viewer.
 function applyInteraction(el, view, ctx) {
  const to = typeof view.toState === 'string' && ctx.stateSet && ctx.stateSet.has(view.toState) ? view.toState : null
  if (!to || to === ctx.stateKey) return
  el.style.cursor = 'pointer'
  el.tabIndex = 0
  el.setAttribute('role', 'button')
  el.addEventListener('click', ev => {
   ev.stopPropagation()
   setDocumentState(to)
  })
  el.addEventListener('keydown', ev => {
   if (ev.key === 'Enter' || ev.key === ' ' || ev.key === 'Spacebar') {
    ev.preventDefault()
    ev.stopPropagation()
    setDocumentState(to)
   }
  })
 }

 function parseDim(value, allowHug, fallbackMode, fallbackPx) {
  if (value === 'fill') return {mode: 'fill', px: 0}
  if (typeof value === 'number' && isFinite(value)) return {mode: 'num', px: clamp(value, 0, 1000000)}
  if (value === 'hug' && allowHug) return {mode: 'hug', px: 0}
  if (fallbackMode === 'hug') return {mode: 'hug', px: 0}
  return {mode: 'num', px: fallbackPx}
 }

 function parsePadding(value) {
  if (typeof value === 'number' && isFinite(value)) {
   const p = clamp(value, 0, 20000)
   return [p, p, p, p]
  }
  if (Array.isArray(value) && value.length === 4) {
   return [0, 1, 2, 3].map(i => num(value[i], 0, 20000, 0))
  }
  return [0, 0, 0, 0]
 }

 function parseLayout(v) { return LAYOUTS.has(v) ? v : 'column' }
 function parseAlign(v) { return ALIGNS.has(v) ? v : 'start' }
 function parseJustify(v) { return JUSTIFIES.has(v) ? v : 'start' }
 function alignCss(v) { return v === 'center' ? 'center' : v === 'end' ? 'flex-end' : v === 'stretch' ? 'stretch' : 'flex-start' }
 function justifyCss(v) { return v === 'center' ? 'center' : v === 'end' ? 'flex-end' : v === 'between' ? 'space-between' : 'flex-start' }

 function resolveColor(value, ctx) {
  if (typeof value !== 'string') return value == null ? {css: null} : {css: null, problem: 'invalid'}
  if (HEX_RE.test(value)) return {css: value}
  const m = REF_RE.exec(value)
  if (m) {
   const hex = ctx.themeColors.get(m[1])
   if (typeof hex === 'string' && HEX_RE.test(hex)) return {css: hex}
   return {css: null, problem: 'missing-resource'}
  }
  return {css: null, problem: 'invalid'}
 }

 function resolveText(value, ctx, id) {
  if (typeof value !== 'string') return ''
  const m = REF_RE.exec(value)
  if (m) {
   if (!ctx.localeMap.has(m[1])) { addRenderIssue(id, 'missing-resource'); return '' }
   const text = ctx.localeMap.get(m[1])
   if (typeof text === 'string') return text.slice(0, 200000)
   addRenderIssue(id, 'missing-resource')
   return ''
  }
  return value.slice(0, 200000)
 }

 function sanitizeFamily(v) {
  if (typeof v !== 'string') return 'Inter'
  const clean = v.slice(0, 64)
  return /^[A-Za-z][A-Za-z0-9 _-]*$/.test(clean) ? clean : 'Inter'
 }

 function parseViewBox(v, wPx, hPx) {
  const fb = '0 0 ' + (wPx || 100) + ' ' + (hPx || 100)
  if (typeof v !== 'string' || v.length > 200) return fb
  const parts = v.trim().split(/[\s,]+/)
  if (parts.length !== 4) return fb
  const nums = []
  for (const p of parts) {
   if (!NUMBER_RE.test(p)) return fb
   const n = Number(p)
   if (!isFinite(n)) return fb
   nums.push(n)
  }
  if (nums[2] <= 0 || nums[3] <= 0) return fb
  return nums.join(' ')
 }

 // ---------- sizing ----------
 function applyFlexItem(el, w, h, layout, parentAlign) {
  if (layout === 'row') {
   if (w.mode === 'fill') {
    el.style.flexGrow = '1'; el.style.flexShrink = '1'; el.style.flexBasis = '0%'
    el.style.width = 'auto'; el.style.minWidth = '0'
   } else if (w.mode === 'num') {
    el.style.flex = '0 0 auto'; el.style.width = w.px + 'px'
   } else {
    el.style.flex = '0 0 auto'; el.style.width = 'auto'
   }
   if (h.mode === 'fill') { el.style.alignSelf = 'stretch'; el.style.height = 'auto' }
   else if (h.mode === 'num') { el.style.height = h.px + 'px' }
   else { el.style.height = 'auto'; if (parentAlign === 'stretch') el.style.alignSelf = 'flex-start' }
  } else {
   if (w.mode === 'fill') { el.style.alignSelf = 'stretch'; el.style.width = 'auto' }
   else if (w.mode === 'num') { el.style.width = w.px + 'px' }
   else { el.style.width = 'auto'; if (parentAlign === 'stretch') el.style.alignSelf = 'flex-start' }
   if (h.mode === 'fill') {
    el.style.flexGrow = '1'; el.style.flexShrink = '1'; el.style.flexBasis = 'auto'; el.style.height = 'auto'
   } else if (h.mode === 'num') {
    el.style.flex = '0 0 auto'; el.style.height = h.px + 'px'
   } else {
    el.style.flex = '0 0 auto'; el.style.height = 'auto'
   }
  }
 }

 function applyFreeItem(el, w, h, x, y, parent) {
  el.style.position = 'absolute'
  el.style.left = (parent.padL + x) + 'px'
  el.style.top = (parent.padT + y) + 'px'
  el.style.flex = '0 0 auto'
  if (w.mode === 'fill') { el.style.right = parent.padR + 'px'; el.style.width = 'auto' }
  else if (w.mode === 'num') { el.style.width = w.px + 'px' }
  else { el.style.width = 'auto' }
  if (h.mode === 'fill') { el.style.bottom = parent.padB + 'px'; el.style.height = 'auto' }
  else if (h.mode === 'num') { el.style.height = h.px + 'px' }
  else { el.style.height = 'auto' }
 }

 // ---------- DOM construction ----------
 function makeStub(id, view, ctx, parent) {
  const el = document.createElement('div')
  if (id) el.setAttribute('data-node', id)
  el.style.boxSizing = 'border-box'
  const op = num(view.opacity, 0, 1, 1)
  if (op < 1) el.style.opacity = String(op)
  if (view.hidden === true) el.style.display = 'none'
  const w = parseDim(view.w, true, 'hug', 0)
  const h = parseDim(view.h, true, 'hug', 0)
  if (parent.root) {
   el.style.width = ctx.rootWidth + 'px'
   if (h.mode === 'num') el.style.height = h.px + 'px'
   else el.style.height = 'auto'
  } else if (parent.isFree) {
   applyFreeItem(el, w, h, num(view.x, -1000000, 1000000, 0), num(view.y, -1000000, 1000000, 0), parent)
  } else {
   applyFlexItem(el, w, h, parent.layout, parent.align)
  }
  return el
 }

 function buildNode(rawNode, ctx, parent) {
  if (!isObj(rawNode)) { addRenderIssue('', 'invalid'); return null }
  const rawId = typeof rawNode.id === 'string' && KEY_RE.test(rawNode.id) ? rawNode.id : ''
  const rawType = own(rawNode, 'type') ? rawNode.type : null
  if (!TYPES.has(rawType)) { addRenderIssue(rawId, 'invalid'); return null }
  if (parent.root && rawType !== 'frame') { addRenderIssue(rawId, 'invalid'); return null }

  let type = rawType
  const id = rawId
  let view = baseView(rawNode, ctx.isMobile, ctx.stateKey)
  let compKey = null
  if (view.hidden === true) return null

  if (type === 'instance') {
   const ck = typeof view.component === 'string' && KEY_RE.test(view.component) ? view.component : ''
   const comp = ck ? components.get(ck) : null
   if (!comp) { addRenderIssue(id, 'missing-resource'); return makeStub(id, view, ctx, parent) }
   if (ctx.stack.indexOf(ck) !== -1 || ctx.stack.length >= 16) { addRenderIssue(id, 'invalid'); return makeStub(id, view, ctx, parent) }
   if (comp.type !== 'frame') { addRenderIssue(id, 'invalid'); return makeStub(id, view, ctx, parent) }
   const cv = baseView(comp, ctx.isMobile, ctx.stateKey)
   const eff = Object.create(null)
   for (const k of FRAME_STYLE_KEYS) if (own(cv, k)) eff[k] = cv[k]
   for (const k of ['w', 'h']) { if (own(view, k)) eff[k] = view[k]; else if (own(cv, k)) eff[k] = cv[k] }
   for (const k of ['x', 'y', 'opacity', 'name', 'hidden', 'toState']) { if (own(view, k)) eff[k] = view[k]; else if (own(cv, k)) eff[k] = cv[k] }
   view = eff
   type = 'frame'
   compKey = ck
  }

  if (view.hidden === true) return null
  if (ctx.depth > 64 || ctx.count.n >= 8000) { addRenderIssue(id, 'invalid'); return null }
  const seq = ++ctx.count.n
  if (!id) addRenderIssue('', 'invalid')
  const domId = id || ('n' + seq)

  let el
  let meta = null

  const isFrameLike = type === 'frame'
  if (isFrameLike) {
   el = document.createElement('div')
   meta = {kind: 'frame', free: false, hugW: false, hugH: false, padR: 0, padB: 0}
   const layout = parseLayout(view.layout)
   const align = parseAlign(view.align)
   const justify = parseJustify(view.justify)
   const pad = parsePadding(view.padding)
   const gap = num(view.gap, 0, 100000, 0)
   const isFree = layout === 'free'
   const isRoot = !!parent.root
   const w = isRoot ? {mode: 'num', px: ctx.rootWidth} : parseDim(view.w, true, 'hug', 0)
   const h = parseDim(view.h, true, 'hug', 0)

   el.style.boxSizing = 'border-box'
   el.style.margin = '0'
   if (isFree) {
    el.style.display = 'block'
    el.style.position = 'relative'
   } else {
    el.style.display = 'flex'
    el.style.flexDirection = layout === 'row' ? 'row' : 'column'
    el.style.gap = gap + 'px'
    el.style.alignItems = alignCss(align)
    el.style.justifyContent = justifyCss(justify)
   }
   el.style.padding = pad[0] + 'px ' + pad[1] + 'px ' + pad[2] + 'px ' + pad[3] + 'px'
   // clip:true is an explicit author choice (clipsContent); never inherited from mobile/state patches.
   const clips = view.clip === true
   if (clips) el.style.overflow = 'hidden'

   if (isRoot) {
    el.style.width = w.px + 'px'
    el.style.flex = '0 0 auto'
    if (h.mode === 'fill') { el.style.minHeight = '100vh'; el.style.height = 'auto' }
    else if (h.mode === 'num') el.style.height = h.px + 'px'
    else el.style.height = 'auto'
   } else if (parent.isFree) {
    applyFreeItem(el, w, h, num(view.x, -1000000, 1000000, 0), num(view.y, -1000000, 1000000, 0), parent)
   } else {
    applyFlexItem(el, w, h, parent.layout, parent.align)
   }
   if (isFree) {
    meta.free = true
    // hug is only auto-sized for free frames (extents of positioned children).
    meta.hugW = !isRoot && w.mode === 'hug'
    meta.hugH = h.mode === 'hug'
    meta.padR = pad[1]; meta.padB = pad[2]
   }

   // fill / radius / opacity
   if (view.fill != null) {
    const c = resolveColor(view.fill, ctx)
    if (c.css) el.style.backgroundColor = c.css
    else if (c.problem) addRenderIssue(domId, c.problem)
   }
   const radius = num(view.radius, 0, 1000000, 0)
   if (radius > 0) el.style.borderRadius = radius + 'px'
   const op = num(view.opacity, 0, 1, 1)
   if (op < 1) el.style.opacity = String(op)

   el.setAttribute('data-node', domId)
   if (compKey) el.setAttribute('data-component', compKey)

   ctx.meta.set(el, meta)

   const rawKids = Array.isArray(view.children) ? view.children.slice(0, 4000) : []
   // Native alpha mask: first child marked mask:true of a free frame with explicit numeric w/h.
   let maskSpec = null
   let maskHost = false
   if (isFree && rawKids.length > 0) {
    const first = rawKids[0]
    const sized = h.mode === 'num' && h.px > 0 && (isRoot ? (typeof view.w === 'number' && isFinite(view.w) && view.w > 0) : (w.mode === 'num' && w.px > 0))
    if (sized && isObj(first) && own(first, 'mask') && first.mask === true) {
     maskHost = true
     maskSpec = buildMaskSpec(first, ctx, pad, isRoot ? ctx.rootWidth : w.px, h.px)
    }
   }
   let maskWrap = null
   if (maskSpec && !maskSpec.invalid) {
    maskWrap = document.createElement('div')
    maskWrap.style.position = 'absolute'
    maskWrap.style.left = '0'
    maskWrap.style.top = '0'
    maskWrap.style.width = '100%'
    maskWrap.style.height = '100%'
    maskWrap.style.margin = '0'
    maskWrap.style.padding = '0'
    maskWrap.style.border = '0'
    maskWrap.style.boxSizing = 'border-box'
    maskWrap.style.overflow = 'hidden'
    maskWrap.style.pointerEvents = 'none'
    const maskUrl = 'url("' + maskSpec.url + '")'
    maskWrap.style.maskImage = maskUrl
    maskWrap.style.webkitMaskImage = maskUrl
    maskWrap.style.maskRepeat = 'no-repeat'
    maskWrap.style.webkitMaskRepeat = 'no-repeat'
    maskWrap.style.maskSize = '100% 100%'
    maskWrap.style.webkitMaskSize = '100% 100%'
    maskWrap.style.maskPosition = '0 0'
    maskWrap.style.webkitMaskPosition = '0 0'
    try { maskWrap.style.maskMode = 'alpha' } catch (_) {}
    try { maskWrap.style.setProperty('-webkit-mask-source-type', 'alpha') } catch (_) {}
    el.appendChild(maskWrap)
   }

   if (rawKids.length > 0) {
    const childParent = {isFree, layout, align, justify, padL: pad[3], padT: pad[0], padR: pad[1], padB: pad[2]}
    const target = maskWrap || el
    if (compKey) ctx.stack.push(compKey)
    try {
     ctx.depth++
     for (let i = maskHost ? 1 : 0; i < rawKids.length; i++) {
      const childEl = buildNode(rawKids[i], ctx, childParent)
      if (childEl) {
       if (maskWrap) childEl.style.pointerEvents = 'auto'
       target.appendChild(childEl)
      }
     }
    } finally {
     ctx.depth--
     if (compKey) ctx.stack.pop()
    }
   }
   applyInteraction(el, view, ctx)
   return el
  }

  // Non-frame nodes
  const shapeDefaults = type === 'text' ? {allowHug: true, fbMode: 'hug', fbPx: 0} : {allowHug: false, fbMode: 'num', fbPx: 100}
  const w = parseDim(view.w, shapeDefaults.allowHug, shapeDefaults.fbMode, shapeDefaults.fbPx)
  const h = parseDim(view.h, shapeDefaults.allowHug, shapeDefaults.fbMode, shapeDefaults.fbPx)

  if (type === 'text') {
   el = document.createElement('div')
   meta = {kind: 'text'}
   el.textContent = resolveText(view.text, ctx, domId)
   el.style.display = 'block'
   el.style.margin = '0'
   el.style.boxSizing = 'border-box'
   el.style.fontFamily = sanitizeFamily(view.fontFamily)
   el.style.fontSize = num(view.fontSize, 1, 2000, 16) + 'px'
   el.style.fontWeight = String(Math.round(num(view.weight, 1, 1000, 400)))
   el.style.lineHeight = String(num(view.lineHeight, 0.1, 10, 1.25))
   el.style.letterSpacing = num(view.spacing, -100, 500, 0) + 'px'
   el.style.textAlign = TEXT_ALIGNS.has(view.textAlign) ? view.textAlign : 'left'
   el.style.whiteSpace = 'pre-wrap'
   el.style.overflowWrap = 'break-word'
   el.style.wordBreak = 'normal'
   let color = '#000000'
   if (view.fill != null) {
    const c = resolveColor(view.fill, ctx)
    if (c.css) color = c.css
    else if (c.problem) addRenderIssue(domId, c.problem)
   }
   el.style.color = color
   const radius = num(view.radius, 0, 1000000, 0)
   if (radius > 0) el.style.borderRadius = radius + 'px'
   const op = num(view.opacity, 0, 1, 1)
   if (op < 1) el.style.opacity = String(op)
   el.setAttribute('data-node', domId)
   ctx.meta.set(el, meta)
   if (parent.isFree) applyFreeItem(el, w, h, num(view.x, -1000000, 1000000, 0), num(view.y, -1000000, 1000000, 0), parent)
   else applyFlexItem(el, w, h, parent.layout, parent.align)
   applyInteraction(el, view, ctx)
   return el
  }

  if (type === 'rect' || type === 'ellipse') {
   el = document.createElement('div')
   meta = {kind: type}
   el.style.boxSizing = 'border-box'
   el.style.margin = '0'
   el.style.display = 'block'
   let color = '#000000'
   if (view.fill != null) {
    const c = resolveColor(view.fill, ctx)
    if (c.css) color = c.css
    else if (c.problem) addRenderIssue(domId, c.problem)
   }
   el.style.backgroundColor = color
   if (type === 'ellipse') el.style.borderRadius = '50%'
   else {
    const radius = num(view.radius, 0, 1000000, 0)
    if (radius > 0) el.style.borderRadius = radius + 'px'
   }
   const op = num(view.opacity, 0, 1, 1)
   if (op < 1) el.style.opacity = String(op)
   el.setAttribute('data-node', domId)
   ctx.meta.set(el, meta)
   if (parent.isFree) applyFreeItem(el, w, h, num(view.x, -1000000, 1000000, 0), num(view.y, -1000000, 1000000, 0), parent)
   else applyFlexItem(el, w, h, parent.layout, parent.align)
   applyInteraction(el, view, ctx)
   return el
  }

  if (type === 'image') {
   const assetKey = typeof view.asset === 'string' && KEY_RE.test(view.asset) ? view.asset : ''
   const src = assetKey ? assets.get(assetKey) : null
   el = document.createElement('div')
   meta = {kind: 'image'}
   el.style.boxSizing = 'border-box'
   el.style.margin = '0'
   if (!src) {
    addRenderIssue(domId, 'missing-resource')
   } else {
    const img = document.createElement('img')
    img.alt = ''
    img.draggable = false
    img.decoding = 'async'
    img.style.display = 'block'
    img.style.width = '100%'
    img.style.height = '100%'
    img.style.objectFit = FITS.has(view.fit) ? view.fit : 'cover'
    img.style.objectPosition = 'center'
    img.style.margin = '0'
    img.style.borderRadius = 'inherit'
    el.style.overflow = 'visible'
    const pending = new Promise(resolve => {
     let done = false
     const finish = () => { if (!done) { done = true; resolve() } }
     img.addEventListener('load', () => { finish(); requestUpdate({rerender: false}) }, {once: true})
     img.addEventListener('error', () => { addRuntimeIssue(domId, 'missing-resource'); finish(); requestUpdate({rerender: false}) }, {once: true})
     if (typeof img.decode === 'function') img.decode().then(finish, finish)
     setTimeout(finish, 1500)
    })
    ctx.pendingImages.push(pending)
    img.src = src
    el.appendChild(img)
   }
   if (w.mode === 'num' || w.mode === 'fill' || w.mode === 'hug') { /* sizing below */ }
   const radius = num(view.radius, 0, 1000000, 0)
   if (radius > 0) el.style.borderRadius = radius + 'px'
   const op = num(view.opacity, 0, 1, 1)
   if (op < 1) el.style.opacity = String(op)
   el.setAttribute('data-node', domId)
   ctx.meta.set(el, meta)
   if (parent.isFree) applyFreeItem(el, w, h, num(view.x, -1000000, 1000000, 0), num(view.y, -1000000, 1000000, 0), parent)
   else applyFlexItem(el, w, h, parent.layout, parent.align)
   applyInteraction(el, view, ctx)
   return el
  }

  if (type === 'path') {
   el = document.createElement('div')
   meta = {kind: 'path'}
   el.style.boxSizing = 'border-box'
   el.style.margin = '0'
   el.style.display = 'block'
   el.style.position = parent.isFree ? 'absolute' : 'relative'
   el.style.overflow = 'visible'
   const d = typeof view.d === 'string' && view.d.length > 0 && view.d.length <= 500000 ? view.d : null
   if (!d) addRenderIssue(domId, 'invalid')
   let color = '#000000'
   if (view.fill != null) {
    const c = resolveColor(view.fill, ctx)
    if (c.css) color = c.css
    else if (c.problem) addRenderIssue(domId, c.problem)
   }
   const wPx = w.mode === 'num' ? w.px : 100
   const hPx = h.mode === 'num' ? h.px : 100
   const viewBox = parseViewBox(view.viewBox, wPx, hPx)
   const svg = document.createElementNS(SVG_NS, 'svg')
   svg.setAttribute('viewBox', viewBox)
   svg.setAttribute('preserveAspectRatio', 'none')
   svg.setAttribute('aria-hidden', 'true')
   svg.setAttribute('focusable', 'false')
   svg.style.position = 'absolute'
   svg.style.left = '0'
   svg.style.top = '0'
   svg.style.width = '100%'
   svg.style.height = '100%'
   svg.style.display = 'block'
   svg.style.overflow = 'visible'
   svg.style.pointerEvents = 'none'
   if (d) {
    const path = document.createElementNS(SVG_NS, 'path')
    path.setAttribute('d', d)
    path.setAttribute('fill', color)
    svg.appendChild(path)
   }
   el.appendChild(svg)
   const radius = num(view.radius, 0, 1000000, 0)
   if (radius > 0) el.style.borderRadius = radius + 'px'
   const op = num(view.opacity, 0, 1, 1)
   if (op < 1) el.style.opacity = String(op)
   el.setAttribute('data-node', domId)
   ctx.meta.set(el, meta)
   if (parent.isFree) applyFreeItem(el, w, h, num(view.x, -1000000, 1000000, 0), num(view.y, -1000000, 1000000, 0), parent)
   else applyFlexItem(el, w, h, parent.layout, parent.align)
   applyInteraction(el, view, ctx)
   return el
  }

  return null
 }

 // Free frames with w/h "hug" grow to the extents of their positioned children.
 function adjustFreeFrames(el, ctx) {
  if (!el || !el.children) return
  for (const child of Array.from(el.children)) adjustFreeFrames(child, ctx)
  const meta = ctx.meta.get(el)
  if (!meta || !meta.free) return
  let maxR = 0, maxB = 0
  for (const child of el.children) {
   if (child.nodeType !== 1) continue
   const r = Math.max(child.offsetLeft + child.offsetWidth, maxR)
   const b = Math.max(child.offsetTop + child.offsetHeight, maxB)
   maxR = r; maxB = b
  }
  if (meta.hugW) el.style.width = Math.ceil(maxR + meta.padR) + 'px'
  if (meta.hugH) el.style.height = Math.ceil(maxB + meta.padB) + 'px'
 }

 // ---------- target / render loop ----------
 let rootEl = null
 let metaMap = new WeakMap()
 let pendingImages = []
 let renderedInnerWidth = 0
 let renderSeq = 0
 let scheduleToken = 0
 let scheduleTimer = 0
 let pendingRerender = false
 let pendingForce = false
 let observer = null

 function viewportWidth() {
  const w = window.innerWidth || (document.documentElement && document.documentElement.clientWidth) || 1
  return Math.max(1, Math.round(w))
 }

 function normalizeTarget() {
  const t = isObj(rawTarget) ? rawTarget : {}
  const W = viewportWidth()
  let variantW = W
  if (typeof t.width === 'number' && isFinite(t.width)) variantW = Math.max(1, Math.min(100000, Math.round(t.width)))
  const themeKey = themes.size ? (typeof t.theme === 'string' && themes.has(t.theme) ? t.theme : sortedThemes[0]) : null
  const localeKey = locales.size ? (typeof t.locale === 'string' && locales.has(t.locale) ? t.locale : sortedLocales[0]) : null
  const stateKey = stateSet.size ? (typeof t.state === 'string' && stateSet.has(t.state) ? t.state : stateKeys[0]) : null
  let pageId = null
  let pageObj = null
  if (pages.size) {
   if (typeof t.page === 'string' && pages.has(t.page)) pageId = t.page
   else {
    pageId = firstPageId
    if (typeof t.page === 'string') addRenderIssue('', 'missing-resource')
   }
   pageObj = pages.get(pageId)
  }
  return {
   page: pageId,
   width: variantW,
   theme: themeKey,
   locale: localeKey,
   state: stateKey,
   isMobile: variantW <= breakpoint,
   pageObj,
   themeColors: themeKey ? themes.get(themeKey) : EMPTY_MAP,
   localeMap: localeKey ? locales.get(localeKey) : EMPTY_MAP,
   rootWidth: W
  }
 }

 function doRender() {
  renderSeq++
  runtimeIssues = new Map()
  renderIssues = new Map()
  pendingImages = []
  metaMap = new WeakMap()
  renderedInnerWidth = viewportWidth()
  const t = normalizeTarget()
  currentTarget = t
  document.body.style.minHeight = '0px'
  let root = null
  let ctx = null
  if (t.pageObj) {
   ctx = {
    isMobile: t.isMobile, themeColors: t.themeColors, localeMap: t.localeMap,
    stateKey: t.state, stateSet,
    rootWidth: t.rootWidth, meta: metaMap, pendingImages, stack: [], depth: 0, count: {n: 0}
   }
   root = buildNode(t.pageObj.root, ctx, {root: true, layout: 'column', align: 'start', justify: 'start', isFree: false, padL: 0, padT: 0, padR: 0, padB: 0})
  }
  rootEl = root
  document.body.style.backgroundColor = root?.style.backgroundColor || ''
  document.body.replaceChildren(root || document.createTextNode(''))
  // Free frames need layout boxes, so hug sizing runs after insertion.
  if (root) adjustFreeFrames(root, ctx)
  try {
   if (t.locale) document.documentElement.setAttribute('lang', t.locale)
   else document.documentElement.removeAttribute('lang')
  } catch (_) {}
  if (observer) {
   observer.disconnect()
   observer.observe(document.body)
   if (root) observer.observe(root)
  }
  requestUpdate({rerender: false, force: true})
 }

 function requestUpdate(opts) {
  if (!initialized) return
  if (opts && opts.rerender) pendingRerender = true
  if (opts && opts.force) pendingForce = true
  const token = ++scheduleToken
  clearTimeout(scheduleTimer)
  scheduleTimer = setTimeout(() => runUpdate(token), 0)
 }

 async function runUpdate(token) {
  if (pendingRerender) {
   pendingRerender = false
   doRender()
  }
  const seq = renderSeq
  try { await Promise.race([Promise.allSettled(pendingImages.slice()), sleep(500)]) } catch (_) {}
  try { await Promise.race([fontsReady, sleep(500)]) } catch (_) {}
  await nextFrame()
  await nextFrame()
  if (token !== scheduleToken || seq !== renderSeq) return
  const force = pendingForce
  pendingForce = false
  const report = measure()
  const sig = JSON.stringify([report.target, report.height, report.issues])
  if (force || sig !== lastSignature) {
   lastSignature = sig
   postReport(report)
  }
 }

 function postReport(report) {
  try {
   const target = window.parent && window.parent !== window ? window.parent : window
   target.postMessage(report, '*')
  } catch (_) {}
 }

 // ---------- measurement / diagnostics ----------
 function measure() {
  const W = viewportWidth()
  const issues = new Map()
  const merge = map => { for (const [k, v] of map) if (!issues.has(k) && issues.size < 200) issues.set(k, v) }
  merge(assetIssues); merge(renderIssues); merge(runtimeIssues)
  const add = (id, kind) => { if (issues.size < 200) { const k = issueKey(id, kind); if (!issues.has(k)) issues.set(k, {id: String(id), kind: String(kind)}) } }

  document.body.style.minHeight = '0px'
  let maxBottom = 0
  let anyOverflow = false
  const all = rootEl ? [rootEl].concat(Array.from(rootEl.querySelectorAll('[data-node]'))) : []
  const scrollY = window.scrollY || window.pageYOffset || 0
  for (const el of all) {
   if (el.getClientRects().length === 0) continue
   const r = el.getBoundingClientRect()
   const id = el.getAttribute('data-node') || ''
   // Explicit clip:true frames and mask wrappers clip descendants by design.
   let clippedX = false, clippedY = false
   for (let a = el.parentElement; a && a !== document.body && a !== document.documentElement; a = a.parentElement) {
    const acs = getComputedStyle(a)
    if (acs.overflowX !== 'visible') clippedX = true
    if (acs.overflowY !== 'visible') clippedY = true
    if (clippedX && clippedY) break
   }
   if (!clippedY) {
    const bottom = r.bottom + scrollY
    if (bottom > maxBottom) maxBottom = bottom
   }
   if (!clippedX && (r.right > W + 1 || r.left < -1)) { add(id, 'overflow'); anyOverflow = true }
   const tag = el.tagName ? el.tagName.toLowerCase() : ''
   if (tag === 'svg') continue
   const meta = metaMap.get(el)
   if (meta && meta.kind === 'text') {
    const cs = getComputedStyle(el)
    const hiddenX = cs.overflowX !== 'visible'
    const hiddenY = cs.overflowY !== 'visible'
    if (!hiddenX && !clippedX && el.scrollWidth > el.clientWidth + 1) add(id, 'overflow')
    if (!hiddenY && el.scrollHeight > el.clientHeight + 1) add(id, 'clip')
   }
  }
  if (!anyOverflow) {
   const de = document.documentElement
   if ((de && de.scrollWidth > W + 1) || (document.body && document.body.scrollWidth > W + 1)) {
    add(rootEl ? (rootEl.getAttribute('data-node') || '') : '', 'overflow')
   }
  }
  const height = Math.max(0, Math.ceil(maxBottom))
  document.body.style.minHeight = height + 'px'
  const target = {page: currentTarget.page, width: currentTarget.width, theme: currentTarget.theme, locale: currentTarget.locale}
  if (currentTarget.state != null) target.state = currentTarget.state
  return {
   type: 'nekyia:report',
   target,
   height,
   issues: Array.from(issues.values())
  }
 }

 // ---------- boot ----------
 function setupGlobalCss() {
  try {
   const style = document.createElement('style')
   style.setAttribute('data-nekyia-document-style', '')
   style.textContent = 'html,body{margin:0;padding:0;border:0}html{overflow-x:visible;overflow-y:visible}body{width:100%;overflow-x:visible;box-sizing:border-box}*,*::before,*::after{box-sizing:border-box}[data-node]{margin:0}'
   for (const [font, range] of [['__INTER_LATIN__','U+0000-03FF,U+1E00-FFFF'],['__INTER_CYRILLIC__','U+0400-045F,U+0490-0491,U+04B0-04B1,U+2116']]) {
    if (!font.startsWith('_')) style.textContent+='@font-face{font-family:Inter;font-weight:100 900;unicode-range:'+range+';src:url(data:font/woff2;base64,'+font+') format("woff2")}'
   }
   ;(document.head || document.documentElement).appendChild(style)
  } catch (_) {}
 }

 function readPayload() {
  let payload = null
  try {
   const el = document.getElementById('nekyia-document')
   if (el) payload = JSON.parse(el.textContent || 'null')
  } catch (_) { payload = null }
  let docObj = null
  const initial = {page: undefined, width: undefined, theme: undefined, locale: undefined, state: undefined}
  if (isObj(payload)) {
   if (isObj(payload.document)) docObj = payload.document
   if (isObj(payload.target)) {
    initial.page = payload.target.page
    initial.width = payload.target.width
    initial.theme = payload.target.theme
    initial.locale = payload.target.locale
    initial.state = payload.target.state
   }
  }
  return {docObj, initial}
 }

 function onMessage(event) {
  if (event.source !== window.parent && event.source !== window) return
  const data = event.data
  if (!isObj(data)) return
  if (data.type === 'nekyia:target') {
   if (!isObj(data.target)) return
   const t = data.target
   rawTarget = {page: t.page, width: t.width, theme: t.theme, locale: t.locale, state: t.state}
   requestUpdate({rerender: true, force: true})
  } else if (data.type === 'nekyia:check') {
   requestUpdate({rerender: false, force: true})
  }
 }

 function onResize() {
  if (!initialized) return
  if (viewportWidth() !== renderedInnerWidth) requestUpdate({rerender: true, force: true})
  else requestUpdate({rerender: false})
 }

 function init() {
  if (initialized) return
  initialized = true
  setupGlobalCss()
  const {docObj, initial} = readPayload()
  rawTarget = initial
  parseDocument(docObj)

  window.addEventListener('message', onMessage)
  window.addEventListener('resize', onResize)
  if (typeof ResizeObserver === 'function') {
   observer = new ResizeObserver(() => { requestUpdate({rerender: false}) })
  }
  if (document.fonts) {
   if (document.fonts.ready && typeof document.fonts.ready.then === 'function') document.fonts.ready.then(() => requestUpdate({rerender: false}), () => {})
   if (typeof document.fonts.addEventListener === 'function') document.fonts.addEventListener('loadingdone', () => requestUpdate({rerender: false}))
  }
  doRender()
 }

 if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', init, {once: true})
 else init()
})()

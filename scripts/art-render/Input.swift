import Foundation
import CoreGraphics

enum ArtRenderLimits {
    static let maxInputBytes = 96 * 1024 * 1024
    static let maxContentBytes = 5 * 1024 * 1024
    static let maxAggregateContentBytes = 64 * 1024 * 1024
    static let maxCards = 16
    static let minViewport = 16
    static let maxViewport = 2400
    static let minCardDimension = 160
    static let maxCardDimension = 2400
    static let maxDelayMs = 10_000.0
    static let defaultDelayMs = 120.0
    static let maxTimeMs = 3_600_000.0
    static let maxColumns = 6
    static let maxPNGBytes = 4 * 1024 * 1024
    static let overallTimeout: TimeInterval = 30
}

struct InputCrop: Decodable {
    let x: Int
    let y: Int
    let w: Int
    let h: Int
}

struct InputCard: Decodable {
    let v: Int
    let id: String
    let title: String
    let kind: String
    let content: String
    let width: Int
    let height: Int
    let created: Int64
    let parent: String?
}

struct RenderInput: Decodable {
    let cards: [InputCard]
    let width: Int?
    let height: Int?
    let delay: Double?
    let crop: InputCrop?
    let time: Double?
    let columns: Int?
    let blind: Bool?
}

struct InputError: Error {
    let message: String
}

enum CardKind: String {
    case html, svg, text, image
}

struct ValidatedCard {
    let kind: CardKind
    let content: String
    let width: Int
    let height: Int
    let title: String
}

struct RenderPlan {
    let html: String
    let viewportWidth: Int
    let viewportHeight: Int
    let outputWidth: Int
    let outputHeight: Int
    let snapshotRect: CGRect?
    let delayMs: Double
    let timeMs: Double?
}

struct SheetCell {
    let card: ValidatedCard
    let x: Int
    let yLabel: Int
    let yPreview: Int
    let width: Int
    let height: Int
    let stageWidth: Int
    let stageHeight: Int
    let stageLeft: Double
    let stageTop: Double
    let scale: Double
    let letter: String
    let title: String?
}

struct SheetLayout {
    let width: Int
    let height: Int
    let cells: [SheetCell]
}

enum PlanBuilder {
    static func makePlan(from input: RenderInput) throws -> RenderPlan {
        let count = input.cards.count
        guard (1...ArtRenderLimits.maxCards).contains(count) else {
            throw InputError(message: "expected 1 to 16 cards")
        }
        if let columns = input.columns, !(1...ArtRenderLimits.maxColumns).contains(columns) {
            throw InputError(message: "invalid columns")
        }
        if let delay = input.delay,
           !(delay.isFinite && delay >= 0 && delay <= ArtRenderLimits.maxDelayMs) {
            throw InputError(message: "invalid delay")
        }
        if let time = input.time,
           !(time.isFinite && time >= 0 && time <= ArtRenderLimits.maxTimeMs) {
            throw InputError(message: "invalid time")
        }

        var cards: [ValidatedCard] = []
        cards.reserveCapacity(count)
        var aggregate = 0
        for card in input.cards {
            let validated = try validate(card)
            let bytes = validated.content.utf8.count
            guard bytes <= ArtRenderLimits.maxAggregateContentBytes - aggregate else {
                throw InputError(message: "card content too large")
            }
            aggregate += bytes
            cards.append(validated)
        }

        let delay = input.delay ?? ArtRenderLimits.defaultDelayMs
        if count == 1 {
            let card = cards[0]
            if let width = input.width,
               !(ArtRenderLimits.minViewport...ArtRenderLimits.maxViewport).contains(width) {
                throw InputError(message: "invalid width")
            }
            if let height = input.height,
               !(ArtRenderLimits.minViewport...ArtRenderLimits.maxViewport).contains(height) {
                throw InputError(message: "invalid height")
            }
            let viewportW = input.width ?? card.width
            let viewportH = input.height ?? card.height
            var snapshotRect: CGRect?
            var outputW = viewportW
            var outputH = viewportH
            if let crop = input.crop {
                guard crop.x >= 0, crop.y >= 0, crop.w >= 1, crop.h >= 1 else {
                    throw InputError(message: "invalid crop")
                }
                guard crop.w <= viewportW, crop.h <= viewportH,
                      crop.x <= viewportW - crop.w, crop.y <= viewportH - crop.h else {
                    throw InputError(message: "crop outside viewport")
                }
                snapshotRect = CGRect(x: crop.x, y: crop.y, width: crop.w, height: crop.h)
                outputW = crop.w
                outputH = crop.h
            }
            let html = try HTMLBuilder.single(card: card, viewportW: viewportW, viewportH: viewportH)
            return RenderPlan(html: html,
                              viewportWidth: viewportW,
                              viewportHeight: viewportH,
                              outputWidth: outputW,
                              outputHeight: outputH,
                              snapshotRect: snapshotRect,
                              delayMs: delay,
                              timeMs: input.time)
        }

        if input.width != nil || input.height != nil {
            throw InputError(message: "width and height apply to one card")
        }
        if input.crop != nil {
            throw InputError(message: "crop applies to one card")
        }
        let layout = SheetLayoutBuilder.make(cards: cards, columns: input.columns, blind: input.blind ?? false)
        let html = try HTMLBuilder.sheet(layout: layout)
        return RenderPlan(html: html,
                          viewportWidth: layout.width,
                          viewportHeight: layout.height,
                          outputWidth: layout.width,
                          outputHeight: layout.height,
                          snapshotRect: nil,
                          delayMs: delay,
                          timeMs: input.time)
    }

    private static func validate(_ card: InputCard) throws -> ValidatedCard {
        guard card.v == 1,
              validID(card.id),
              (1...100).contains(card.title.count),
              (ArtRenderLimits.minCardDimension...ArtRenderLimits.maxCardDimension).contains(card.width),
              (ArtRenderLimits.minCardDimension...ArtRenderLimits.maxCardDimension).contains(card.height),
              card.created >= 0 else {
            throw InputError(message: "invalid card")
        }
        if let parent = card.parent {
            guard validID(parent), parent != card.id else {
                throw InputError(message: "invalid card")
            }
        }
        guard let kind = CardKind(rawValue: card.kind) else {
            throw InputError(message: "invalid card")
        }
        let bytes = card.content.utf8.count
        guard bytes <= ArtRenderLimits.maxContentBytes else {
            throw InputError(message: "card content too large")
        }
        if kind == .image {
            guard validImageContent(card.content) else {
                throw InputError(message: "invalid card")
            }
        }
        return ValidatedCard(kind: kind,
                             content: card.content,
                             width: card.width,
                             height: card.height,
                             title: card.title)
    }

    private static func validID(_ id: String) -> Bool {
        let bytes = Array(id.utf8)
        guard bytes.count == 32 else { return false }
        for byte in bytes {
            switch byte {
            case 48...57, 97...102: continue
            default: return false
            }
        }
        return true
    }

    private static let imagePrefixes = [
        "data:image/png;base64,",
        "data:image/jpeg;base64,",
        "data:image/webp;base64,"
    ]

    private static func validImageContent(_ content: String) -> Bool {
        guard let prefix = imagePrefixes.first(where: { content.hasPrefix($0) }) else { return false }
        let payload = content.dropFirst(prefix.count)
        guard !payload.isEmpty else { return false }
        var chars = 0
        var padding = 0
        for byte in payload.utf8 {
            switch byte {
            case 65...90, 97...122, 48...57, 43, 47:
                if padding > 0 { return false }
                chars += 1
            case 61:
                padding += 1
                if padding > 2 { return false }
            default:
                return false
            }
        }
        guard chars > 0 else { return false }
        let total = chars + padding
        if padding > 0 && total % 4 != 0 { return false }
        return total % 4 != 1
    }
}

enum SheetLayoutBuilder {
    static func make(cards: [ValidatedCard], columns: Int?, blind: Bool) -> SheetLayout {
        let count = cards.count
        let cols = min(max(columns ?? defaultColumns(count), 1), count)
        let rows = (count + cols - 1) / cols
        let pad = 28
        let colGap = 18
        let rowGap = 22
        let labelHeight = 26
        let labelGap = 6
        let maxSheetWidth = 1800
        let maxSheetHeight = 4096
        let minCellWidth = 120

        let widest = cards.map(\.width).max() ?? 320
        let idealCellWidth = min(760, max(320, widest))
        let widthCap = (maxSheetWidth - 2 * pad - (cols - 1) * colGap) / cols
        var cellWidth = max(minCellWidth, min(idealCellWidth, widthCap))

        var rowRatios: [Double] = []
        rowRatios.reserveCapacity(rows)
        for row in 0..<rows {
            let start = row * cols
            let end = min(count, start + cols)
            let ratio = cards[start..<end].map {
                Double($0.height) / Double($0.width)
            }.max() ?? 0.5625
            rowRatios.append(min(1.5, max(0.36, ratio)))
        }

        func rowHeights(_ width: Int) -> [Int] {
            rowRatios.map { max(40, Int((Double(width) * $0).rounded())) }
        }
        func totalHeight(_ width: Int) -> Int {
            let heights = rowHeights(width)
            return 2 * pad + rows * (labelHeight + labelGap) +
                heights.reduce(0, +) + (rows - 1) * rowGap
        }

        let fixedHeight = 2 * pad + rows * (labelHeight + labelGap) + (rows - 1) * rowGap
        let variable = rowRatios.reduce(0, +)
        if totalHeight(cellWidth) > maxSheetHeight, variable > 0 {
            let limit = Int(floor(Double(maxSheetHeight - fixedHeight) / variable))
            cellWidth = max(minCellWidth, min(cellWidth, limit))
            while totalHeight(cellWidth) > maxSheetHeight, cellWidth > minCellWidth {
                cellWidth -= 1
            }
        }

        let heights = rowHeights(cellWidth)
        let sheetWidth = 2 * pad + cols * cellWidth + (cols - 1) * colGap
        var cells: [SheetCell] = []
        cells.reserveCapacity(count)
        var y = pad
        for row in 0..<rows {
            let rowHeight = heights[row]
            let yLabel = y
            let yPreview = y + labelHeight + labelGap
            let start = row * cols
            let end = min(count, start + cols)
            for index in start..<end {
                let card = cards[index]
                let column = index - start
                let x = pad + column * (cellWidth + colGap)
                let scale = min(Double(cellWidth) / Double(card.width),
                                Double(rowHeight) / Double(card.height))
                let shownWidth = Double(card.width) * scale
                let shownHeight = Double(card.height) * scale
                let stageLeft = (Double(cellWidth) - shownWidth) / 2
                let stageTop = (Double(rowHeight) - shownHeight) / 2
                let scalar = UnicodeScalar(65 + index)!
                cells.append(SheetCell(card: card,
                                       x: x,
                                       yLabel: yLabel,
                                       yPreview: yPreview,
                                       width: cellWidth,
                                       height: rowHeight,
                                       stageWidth: card.width,
                                       stageHeight: card.height,
                                       stageLeft: stageLeft,
                                       stageTop: stageTop,
                                       scale: scale,
                                       letter: String(Character(scalar)),
                                       title: blind ? nil : card.title))
            }
            y = yPreview + rowHeight + rowGap
        }
        let sheetHeight = y - rowGap + pad
        return SheetLayout(width: sheetWidth, height: sheetHeight, cells: cells)
    }

    private static func defaultColumns(_ count: Int) -> Int {
        switch count {
        case 2: return 2
        case 3: return 3
        case 4: return 2
        case 5, 6: return 3
        case 7, 8: return 4
        case 9: return 3
        default: return 4
        }
    }
}

enum HTMLBuilder {
    static let hostCSP = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; frame-src about:; connect-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'; worker-src 'none'"
    static let frameCSP = "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; font-src data:; media-src data: blob:; frame-src 'none'; child-src 'none'; worker-src 'none'; connect-src 'none'; object-src 'none'; form-action 'none'; base-uri 'none'"

    private static let frameScript = #"""
(function(){
'use strict';
// WebKit can suspend animation frames on an occluded window. Provide
// a bounded wake-up for authored draws as well as our own frame barrier.
// A native frame and its timer share the same cancellation token.
const nativeFrame = window.requestAnimationFrame.bind(window);
const cancelNative = window.cancelAnimationFrame.bind(window);
const pending = new Map();
window.requestAnimationFrame = callback => {
  function tick(t) {
    if (!pending.has(id)) return;
    clearTimeout(pending.get(id));
    pending.delete(id);
    callback(t);
  }
  const id = nativeFrame(tick);
  pending.set(id, setTimeout(() => {
    cancelNative(id);
    tick(performance.now());
  }, 65));
  return id;
};
window.cancelAnimationFrame = id => {
  cancelNative(id);
  clearTimeout(pending.get(id));
  pending.delete(id);
};
function delay(ms){return new Promise(function(r){setTimeout(r,ms);});}
function nextFrame(){return new Promise(function(r){requestAnimationFrame(function(){r();});});}
function readyMark(){
  try{
    var b=document.body,d=document.documentElement;
    return (b&&b.dataset&&b.dataset.ready)||(d&&d.dataset&&d.dataset.ready)||'';
  }catch(e){return '';}
}
function pauseSeek(ms){
  var list=[];
  try{list=document.getAnimations?Array.from(document.getAnimations()):[];}catch(e){}
  for(var i=0;i<list.length;i++){
    try{list[i].pause();list[i].currentTime=ms;}catch(e){}
  }
}
async function settle(){
  var start=performance.now();
  while(performance.now()-start<250){
    var m=readyMark();
    if(m==='yes'||m==='error')break;
    await delay(15);
  }
  var m2=readyMark();
  if(m2!==''&&m2!=='yes'&&m2!=='error'){
    var deadline=performance.now()+5000;
    while(performance.now()<deadline){
      var m3=readyMark();
      if(m3==='yes'||m3==='error')break;
      await delay(25);
    }
  }
  try{if(document.fonts&&document.fonts.ready)await Promise.race([document.fonts.ready,delay(1200)]);}catch(e){}
  await nextFrame();
  await nextFrame();
}
// A suspended compositor can leave CSS keyframes at zero while the
// JavaScript clock advances. Sample running animations at the requested
// elapsed time without invoking a custom seek hook or moving paused tracks.
async function elapsed(ms){
  for (const animation of document.getAnimations()) {
    if (!['running','finished'].includes(animation.playState) || animation.playbackRate <= 0) continue;
    const current = animation.currentTime || 0;
    animation.pause();
    animation.currentTime = current < ms || document.hidden ? ms * animation.playbackRate : current;
  }
  await nextFrame();
}
async function seek(ms){
  pauseSeek(ms);
  try{
    if(typeof window.nekyiaSeek==='function'){
      var p=window.nekyiaSeek(ms);
      if(p&&typeof p.then==='function'){
        await Promise.race([Promise.resolve(p).catch(function(){}),delay(1500)]);
      }
    }
  }catch(e){}
  pauseSeek(ms);
  await nextFrame();
  await nextFrame();
}
window.addEventListener('message',function(ev){
  if(ev.source!==window.parent)return;
  var d=ev.data;
  if(!d||(d.__nekyia!=='settle'&&d.__nekyia!=='elapsed'&&d.__nekyia!=='seek'))return;
  if(typeof d.id!=='number')return;
  ev.stopImmediatePropagation();
  var kind=d.__nekyia;
  var job=kind==='seek'?seek(Number(d.ms)||0):kind==='elapsed'?elapsed(Number(d.ms)||0):settle();
  job.then(function(){
    try{window.parent.postMessage({__nekyia:'ack',kind:kind,id:d.id,ok:true},'*');}catch(e){}
  },function(){
    try{window.parent.postMessage({__nekyia:'ack',kind:kind,id:d.id,ok:false},'*');}catch(e){}
  });
},true);
})();
"""#

    private static var framePrefix: String {
        "<meta charset=\"utf-8\"><meta http-equiv=\"Content-Security-Policy\" content=\"\(frameCSP)\"><style>html,body{margin:0}</style><script>\(frameScript)</script>"
    }

    static func single(card: ValidatedCard, viewportW: Int, viewportH: Int) throws -> String {
        let payload: [String: Any] = [
            "mode": "single",
            "framePrefix": framePrefix,
            "single": [
                "kind": card.kind.rawValue,
                "content": card.content,
                "stageW": viewportW,
                "stageH": viewportH
            ]
        ]
        return try hostPage(payload: payload, viewportW: viewportW, viewportH: viewportH)
    }

    static func sheet(layout: SheetLayout) throws -> String {
        let cells: [[String: Any]] = layout.cells.map { cell in
            var item: [String: Any] = [
                "kind": cell.card.kind.rawValue,
                "content": cell.card.content,
                "x": cell.x,
                "yLabel": cell.yLabel,
                "yPreview": cell.yPreview,
                "w": cell.width,
                "h": cell.height,
                "stageW": cell.stageWidth,
                "stageH": cell.stageHeight,
                "stageLeft": cell.stageLeft,
                "stageTop": cell.stageTop,
                "scale": cell.scale,
                "letter": cell.letter
            ]
            if let title = cell.title {
                item["title"] = title
            }
            return item
        }
        let payload: [String: Any] = [
            "mode": "sheet",
            "framePrefix": framePrefix,
            "cells": cells
        ]
        return try hostPage(payload: payload, viewportW: layout.width, viewportH: layout.height)
    }

    private static func hostPage(payload: [String: Any], viewportW: Int, viewportH: Int) throws -> String {
        let payloadJSON = try safeJSON(payload)
        let script = hostScriptTemplate.replacingOccurrences(of: "__NEKYIA_PAYLOAD__", with: payloadJSON)
        return """
        <!doctype html>
        <html lang="en"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(hostCSP)">
        <style>
        *{box-sizing:border-box}
        html,body{margin:0;padding:0;background:#000;overflow:hidden;width:\(viewportW)px;height:\(viewportH)px}
        #root{position:absolute;left:0;top:0;width:\(viewportW)px;height:\(viewportH)px;overflow:hidden;background:#000}
        </style>
        </head><body><div id="root"></div>
        <script>
        \(script)
        </script></body></html>
        """
    }

    private static func safeJSON(_ object: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object, options: [])
        var text = String(decoding: data, as: UTF8.self)
        text = text.replacingOccurrences(of: "<", with: "\\u003c")
        text = text.replacingOccurrences(of: ">", with: "\\u003e")
        text = text.replacingOccurrences(of: "&", with: "\\u0026")
        text = text.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
        text = text.replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return text
    }

    private static let hostScriptTemplate = #"""
    (function(){
    'use strict';
    const DATA = __NEKYIA_PAYLOAD__;
    const root = document.getElementById('root');
    const frameState = [];
    const loads = [];
    let rpcSeq = 0;
    const sleep = ms => new Promise(r => setTimeout(r, ms));
    const raf2 = () => Promise.race([
      new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r()))),
      sleep(100)
    ]);

    function waitFrameLoad(frame) {
      return new Promise((resolve, reject) => {
        let done = false;
        const timer = setTimeout(() => {
          if (!done) { done = true; reject(new Error('frame_load')); }
        }, 8000);
        frame.addEventListener('load', () => {
          if (!done) { done = true; clearTimeout(timer); resolve(); }
        }, { once: true });
      });
    }

    function makeStage(cell) {
      const stage = document.createElement('div');
      if (DATA.mode === 'single') {
        stage.style.cssText = 'position:absolute;left:0;top:0;width:' + cell.stageW + 'px;height:' + cell.stageH + 'px;overflow:hidden;background:#000;';
      } else {
        stage.style.cssText = 'position:absolute;left:' + cell.stageLeft + 'px;top:' + cell.stageTop + 'px;width:' + cell.stageW + 'px;height:' + cell.stageH + 'px;transform:scale(' + cell.scale + ');transform-origin:0 0;overflow:hidden;background:#000;';
      }
      let loadPromise = null;
      if (cell.kind === 'html') {
        const frame = document.createElement('iframe');
        frame.setAttribute('sandbox', 'allow-scripts');
        frame.setAttribute('allow', "camera 'none'; microphone 'none'; geolocation 'none'; clipboard-read 'none'; clipboard-write 'none'; display-capture 'none'; encrypted-media 'none'; fullscreen 'none'; payment 'none'; usb 'none'; serial 'none'; bluetooth 'none'; midi 'none'; autoplay 'none'; picture-in-picture 'none'");
        frame.setAttribute('referrerpolicy', 'no-referrer');
        frame.setAttribute('tabindex', '-1');
        frame.style.cssText = 'display:block;width:100%;height:100%;border:0;margin:0;padding:0;background:transparent;pointer-events:none;';
        loadPromise = waitFrameLoad(frame);
        frame.srcdoc = DATA.framePrefix + cell.content;
        frameState.push({ el: frame });
        stage.appendChild(frame);
      } else if (cell.kind === 'svg' && cell.content.trim().length === 0) {
        loadPromise = Promise.resolve();
      } else if (cell.kind === 'svg' || cell.kind === 'image') {
        const img = document.createElement('img');
        img.alt = '';
        img.draggable = false;
        img.style.cssText = 'display:block;width:100%;height:100%;margin:0;border:0;object-fit:contain;background:#000;pointer-events:none;';
        loadPromise = new Promise((resolve, reject) => {
          let done = false;
          const timer = setTimeout(() => {
            if (!done) { done = true; reject(new Error('image_load')); }
          }, 8000);
          img.addEventListener('load', () => {
            if (!done) { done = true; clearTimeout(timer); resolve(); }
          }, { once: true });
          img.addEventListener('error', () => {
            if (!done) { done = true; clearTimeout(timer); reject(new Error('image_load')); }
          }, { once: true });
        });
        img.src = cell.kind === 'svg'
          ? 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(cell.content)
          : cell.content;
        stage.appendChild(img);
        loadPromise = loadPromise.then(() => img.decode ? img.decode().catch(() => {}) : undefined);
      } else {
        const pre = document.createElement('pre');
        pre.textContent = cell.content;
        pre.style.cssText = 'display:block;width:100%;height:100%;margin:0;border:0;box-sizing:border-box;padding:32px;color:#ededee;font:24px/1.5 -apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif;white-space:pre-wrap;overflow-wrap:anywhere;overflow:hidden;background:transparent;';
        stage.appendChild(pre);
      }
      return { stage, loadPromise };
    }

    function rpc(frame, kind, ms) {
      return new Promise(resolve => {
        const id = ++rpcSeq;
        let settled = false;
        const onMessage = ev => {
          if (ev.source !== frame.contentWindow) return;
          const d = ev.data;
          if (!d || d.__nekyia !== 'ack' || d.kind !== kind || d.id !== id) return;
          finish(d.ok === true);
        };
        const timer = setTimeout(() => finish(false), 6500);
        function finish(ok) {
          if (settled) return;
          settled = true;
          clearTimeout(timer);
          window.removeEventListener('message', onMessage, true);
          resolve(ok);
        }
        window.addEventListener('message', onMessage, true);
        try { frame.contentWindow.postMessage({ __nekyia: kind, id: id, ms: ms }, '*'); }
        catch (e) { finish(false); }
      });
    }

    if (DATA.mode === 'single') {
      const built = makeStage(DATA.single);
      root.appendChild(built.stage);
      loads.push(built.loadPromise);
    } else {
      for (const cell of DATA.cells) {
        const label = document.createElement('div');
        label.style.cssText = 'position:absolute;left:' + cell.x + 'px;top:' + cell.yLabel + 'px;width:' + cell.w + 'px;height:26px;display:flex;align-items:center;gap:8px;overflow:hidden;white-space:nowrap;';
        const letter = document.createElement('span');
        letter.textContent = cell.letter;
        letter.style.cssText = 'flex:none;color:#fff;font:700 18px/26px -apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif;letter-spacing:0.04em;';
        label.appendChild(letter);
        if (typeof cell.title === 'string' && cell.title.length) {
          const title = document.createElement('span');
          title.textContent = cell.title;
          title.style.cssText = 'min-width:0;overflow:hidden;text-overflow:ellipsis;color:#98989f;font:500 13px/26px -apple-system,BlinkMacSystemFont,"Helvetica Neue",sans-serif;';
          label.appendChild(title);
        }
        root.appendChild(label);
        const preview = document.createElement('div');
        preview.style.cssText = 'position:absolute;left:' + cell.x + 'px;top:' + cell.yPreview + 'px;width:' + cell.w + 'px;height:' + cell.h + 'px;overflow:hidden;border-radius:8px;background:#000;box-shadow:inset 0 0 0 1px #232326;';
        const built = makeStage(cell);
        preview.appendChild(built.stage);
        root.appendChild(preview);
        loads.push(built.loadPromise);
      }
    }

    window.__nekyiaSettle = async function() {
      try {
        await Promise.all(loads);
        const results = await Promise.all(frameState.map(f => rpc(f.el, 'settle', null)));
        if (results.some(ok => !ok)) return 'frame_settle';
        try { await Promise.race([document.fonts.ready, sleep(1500)]); } catch (e) {}
        await raf2();
        return 'ok';
      } catch (e) {
        if (e && e.message === 'frame_load') return 'frame_load';
        if (e && e.message === 'image_load') return 'image_load';
        return 'settle_error';
      }
    };

    window.__nekyiaSeek = async function(ms) {
      try {
        const results = await Promise.all(frameState.map(f => rpc(f.el, 'seek', ms)));
        if (results.some(ok => !ok)) return 'frame_seek';
        await raf2();
        return 'ok';
      } catch (e) { return 'seek_error'; }
    };

    window.__nekyiaPaint = async function(elapsed) {
      if(elapsed >= 0 && frameState.length){
        const status = await Promise.all(frameState.map(f => rpc(f.el, 'elapsed', elapsed)));
        if (!status.every(Boolean)) return 'frame_seek';
      }
      try { await raf2(); return 'ok'; } catch (e) { return 'paint_error'; }
    };
    })();
    """#
}

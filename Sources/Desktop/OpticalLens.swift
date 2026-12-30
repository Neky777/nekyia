#if PRISM_OPTICS
import AppKit
@preconcurrency import Metal
import LabTerm

// The two lenses share a library. Return the completed surface to AppKit
// without ever waiting on a command buffer on the UI thread.
@MainActor
final class OpticalRenderer {
    private static let library: MTLLibrary? = {
        guard let device=MTLCreateSystemDefaultDevice(),
              let file=Bundle.main.url(forResource:"PrismLens",withExtension:"metal"),
              let source=try? String(contentsOf:file,encoding:.utf8) else {return nil}
        do {return try device.makeLibrary(source:source,options:nil)}
        catch {fputs("Optics shader: \(error)\n",stderr);return nil}
    }()
    let queue: MTLCommandQueue
    let pipeline: MTLRenderPipelineState
    var device: MTLDevice {queue.device}

    init?(_ name:String) {
        guard let lib=Self.library,let queue=lib.device.makeCommandQueue(),
              let fragment=lib.makeFunction(name:name) else {return nil}
        self.queue=queue
        let d=MTLRenderPipelineDescriptor()
        d.vertexFunction=lib.makeFunction(name:"cover")
        d.fragmentFunction=fragment
        d.colorAttachments[0].pixelFormat = .bgra8Unorm
        do {pipeline=try lib.device.makeRenderPipelineState(descriptor:d)}
        catch {fputs("Optics pipeline: \(error)\n",stderr);return nil}
    }

    func finish(_ cmd:MTLCommandBuffer,_ dst:MTLTexture,
                done:@escaping @MainActor (CGImage?)->Void) {
        // Callers retain exclusive use of dst until done has returned. An
        // interrupted transition starts with a fresh surface.
        cmd.addCompletedHandler { result in
            let w=dst.width,h=dst.height
            let info=CGBitmapInfo.byteOrder32Little.rawValue|CGImageAlphaInfo.premultipliedFirst.rawValue
            var finished:CGImage?
            if result.status == .completed,
               let bitmap=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:4*w,
                                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:info),let bytes=bitmap.data {
                dst.getBytes(bytes,bytesPerRow:4*w,from:MTLRegionMake2D(0,0,w,h),mipmapLevel:0)
                finished=bitmap.makeImage()
            }
            let output=finished
            DispatchQueue.main.async {done(output)}
        }
        cmd.commit()
    }
}

// Only the private optics application creates this view. A terminal publishes
// a frame on redraw, never on a timer. All GPU work is confined to this app.
final class OpticalLens: NSImageView {
    private let toolbar:Bool
    private let renderer: OpticalRenderer
    var sourceCount:Int {sources.count}
    private var device: MTLDevice {renderer.device}
    private var busy = false
    private var epoch = 0
    private var plate: MTLTexture?
    private var changed = false
    private var sources = [ObjectIdentifier:Region]()
    private weak var host: Host?
    private(set) var rendered = 0
    private(set) var received = 0
    private final class Region {
        weak var term: InputTerminal?
        var frame: OpticalFrame?
        var detach: (@MainActor () -> Void)?
    }
    override func hitTest(_ point:NSPoint) -> NSView? { nil }
    init?(host:Host,toolbar:Bool = false) {
        self.toolbar=toolbar
        guard let renderer=OpticalRenderer("prismLens") else {return nil}
        self.renderer=renderer
        super.init(frame:.zero)
        self.host=host
        imageScaling = .scaleAxesIndependently
        isEditable = false
        wantsLayer = true
    }
    required init(coder:NSCoder) {fatalError()}

    private func area(_ term:InputTerminal) -> CGRect {
        guard let win = term.window, let panel = window else {return .zero}
        let r = win.convertToScreen(term.convert(term.bounds,to:nil))
        let port=panel.convertToScreen(convert(bounds,to:nil))
        return CGRect(x:r.minX-port.minX,y:port.maxY-r.maxY,width:r.width,height:r.height)
    }
    func updateSources() {
        guard let host, let panel = window, !isHidden else {return}
        let target = panel.frame.size
        if !toolbar,frame.size != target {frame = CGRect(origin:.zero,size:target)}
        let sample = bounds.insetBy(dx:-32,dy:-32)
        var keep = Set<ObjectIdentifier>()
        var panes=Array(host.windows.values)
        if toolbar {panes += host.root.workers.liveIDs.compactMap{host.root.workers.liveTerminal($0.id)}}
        for pane in panes {
            let term = pane.term
            guard term.window === host.window,term.isUsingMetalRenderer,!term.isHiddenOrHasHiddenAncestor,
                  !term.visibleRect.isEmpty,
                  sample.intersects(area(term)) else {continue}
            let id = ObjectIdentifier(term)
            keep.insert(id)
            if sources[id] != nil {continue}
            let region = Region()
            region.term = term
            let rows=toolbar ? Int(ceil(104*panel.backingScaleFactor)) : Int.max
            region.detach = term.watchOpticalFrames(maxPixelRows:rows) { [weak region,weak self] image in
                guard let region, let self else {return}
                region.frame = image
                self.received += 1
                self.redraw()
            }
            if region.detach != nil {sources[id] = region}
        }
        for key in Array(sources.keys) where !keep.contains(key) {sources.removeValue(forKey:key)?.detach?()}
        redraw()
    }
    func redraw() {
        guard !changed else {return}
        changed = true
        if !busy { DispatchQueue.main.async { [weak self] in self?.render() } }
    }
    func stop() {
        for r in sources.values {r.detach?()}
        sources.removeAll()
        plate = nil
        image = nil
        changed = false
        epoch += 1
    }

    // Composite the finished Metal image in AppKit, where an auxiliary
    // borderless window can otherwise lose its independent drawable.
    // One frame in flight, coalesce key repeats and movement to the latest.
    private func render() {
        guard !busy,changed,!isHidden,let window else {return}
        changed=false
        let w=Int(bounds.width*window.backingScaleFactor),h=Int(bounds.height*window.backingScaleFactor)
        guard w>0,h>0 else {return}
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
        desc.storageMode = .shared
        desc.usage = .renderTarget
        guard let dst=device.makeTexture(descriptor:desc),let cmd=renderer.queue.makeCommandBuffer() else {return}
        let scale = CGFloat(dst.width)/bounds.width, pad = Int(round(scale*32))
        let width=dst.width+2*pad, height=dst.height+2*pad
        if plate?.width != width || plate?.height != height {
            let descriptor=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:width,height:height,mipmapped:true)
            descriptor.storageMode = .private
            descriptor.usage = [.renderTarget,.shaderRead]
            plate=device.makeTexture(descriptor:descriptor)
        }
        guard let plate else {return}
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = plate
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].clearColor = MTLClearColorMake(0,0,0,1)
        pass.colorAttachments[0].storeAction = .store
        cmd.makeRenderCommandEncoder(descriptor:pass)?.endEncoding()
        guard let blit=cmd.makeBlitCommandEncoder() else {return}
        for region in sources.values {
            guard let term = region.term, let src=region.frame?.texture,
                  src.device.registryID == device.registryID, src.pixelFormat == plate.pixelFormat else {continue}
            let r=area(term)
            let x=pad+Int(round(r.minX*scale)), y=pad+Int(round(r.minY*scale))
            let sx=max(-x,0), sy=max(-y,0), dx=max(x,0), dy=max(y,0)
            let w=min(width-dx,src.width-sx), h=min(height-dy,src.height-sy)
            guard w>0 && h>0 else {continue}
            blit.copy(from:src,sourceSlice:0,sourceLevel:0,sourceOrigin:.init(x:sx,y:sy,z:0),
                      sourceSize:.init(width:w,height:h,depth:1),to:plate,destinationSlice:0,
                      destinationLevel:0,destinationOrigin:.init(x:dx,y:dy,z:0))
        }
        blit.generateMipmaps(for:plate)
        blit.endEncoding()
        pass.colorAttachments[0].texture = dst
        pass.colorAttachments[0].loadAction = .dontCare
        guard let encoder=cmd.makeRenderCommandEncoder(descriptor:pass) else {return}
        var params = SIMD4<Float>(Float(bounds.width),Float(bounds.height),Float(scale),21)
        var bar = SIMD4<Float>.zero
        if toolbar {
            params.w=Float(min(bounds.width,bounds.height)/2)
            let opening=(superview as? PrismBarBase)?.opening ?? .zero
            bar=SIMD4<Float>(1,Float(opening.x-frame.minX),Float(opening.y-frame.minX),0)
        }
        encoder.setFragmentBytes(&bar,length:MemoryLayout.size(ofValue:bar),index:1)
        encoder.setRenderPipelineState(renderer.pipeline)
        encoder.setFragmentTexture(plate,index:0)
        encoder.setFragmentBytes(&params,length:MemoryLayout.size(ofValue:params),index:0)
        encoder.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        encoder.endEncoding()
        let size = bounds.size, ticket = epoch
        busy = true
        renderer.finish(cmd,dst) { [weak self] output in
            guard let self else {return}
            if self.epoch == ticket,self.bounds.size == size,let output {
                self.image = NSImage(cgImage:output,size:size)
                self.rendered += 1
            }
            self.busy=false
            if self.changed {self.render()}
        }
    }
}
#endif

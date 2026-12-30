#if PRISM_OPTICS
import AppKit
import Metal

// Shares the rows' flipped document coordinates. Scrolling and clipping are
// native, and the optical surface is never a responder or a drag target.
final class OpticalSelection: NSImageView {
    private let gpu: OpticalRenderer
    private var link: CADisplayLink?
    private var start: CFTimeInterval = 0
    private var duration: CFTimeInterval = 0
    private var origin: CGFloat = 0
    private var destination = CGRect.zero
    private var scale: CGFloat = 0
    private var strip: MTLTexture?
    private var top: CGFloat = 0
    private var surface: MTLTexture?
    private var resting: NSImage?
    private var generation = 0
    private var pending = false
    var moving:Bool {link != nil}

    init?(pipeline:String) {
        guard let gpu=OpticalRenderer(pipeline) else {return nil}
        self.gpu=gpu
        super.init(frame:.zero)
        isEditable=false
        imageScaling = .scaleAxesIndependently
        setAccessibilityElement(false)
        wantsLayer=true
        layer?.cornerRadius=11
        isHidden=true
    }
    required init(coder:NSCoder) {fatalError()}
    override func hitTest(_ point:NSPoint) -> NSView? {nil}

    private func stop() {
        generation += 1
        link?.invalidate()
        link=nil
        strip=nil
        if pending {surface=nil}
        pending=false
    }
    func clearTarget() {
        stop()
        destination = .zero
        isHidden=true
    }
    func follow(_ row:NavRow?,in document:Surface) {
        guard let row,let screen=document.window,!document.isHiddenOrHasHiddenAncestor,
              row.frame.width>24,row.frame.height>0 else {clearTarget();return}
        if superview !== document {document.addSubview(self)}
        let target=row.frame
        let resized=target.size != destination.size || scale != screen.backingScaleFactor
        if !resized && target==destination && !isHidden {return}
        stop()
        if resized {resting=nil;surface=nil}
        scale=screen.backingScaleFactor
        origin=frame.minY
        let distance=abs(origin-target.minY)
        let animate = !resized && !isHidden && resting != nil && screen.isVisible &&
            distance>1 && distance<=300 && document.visibleRect.intersects(frame) &&
            document.visibleRect.intersects(target) && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        destination=target
        isHidden=false
        guard animate else {settle();return}

        // Capture only the local rows along the route, once, before motion.
        // A new click starts from the last displayed frame, even mid-flight.
        let region=frame.union(target)
        top=region.minY
        strip=backdrop(document,region)
        guard strip != nil else {settle();return}
        duration=min(0.260,max(0.180,0.150+0.001*distance))
        start=CACurrentMediaTime()
        let clock=displayLink(target:self,selector:#selector(advance))
        link=clock
        clock.add(to:.main,forMode:.common)
    }
    private func settle() {
        stop()
        frame=destination
        image=resting
        layer?.backgroundColor = resting == nil ? PrismChrome.chosen.cgColor : nil
        if resting == nil {render(destination,amount:0)}
    }
    @objc private func advance() {
        let t=min(1,(CACurrentMediaTime()-start)/duration)
        if t>=1 || window==nil || isHiddenOrHasHiddenAncestor {settle();return}
        guard !pending else {return}
        let eased=t*t*(3-2*t)
        var r=destination
        r.origin.y=((origin+(r.minY-origin)*eased)*scale).rounded()/scale
        render(r,amount:Float(4*eased*(1-eased)))
    }

    private func texture(_ size:CGSize,usage:MTLTextureUsage) -> MTLTexture? {
        let w=Int((size.width*scale).rounded()),h=Int((size.height*scale).rounded())
        guard w>0,h>0 else {return nil}
        let d=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:.bgra8Unorm,width:w,height:h,mipmapped:false)
        d.storageMode = .shared
        d.usage=usage
        return gpu.device.makeTexture(descriptor:d)
    }
    private func backdrop(_ doc:Surface,_ region:CGRect) -> MTLTexture? {
        guard let sample=texture(region.size,usage:.shaderRead) else {return nil}
        let w=sample.width,h=sample.height
        let info=CGBitmapInfo.byteOrder32Little.rawValue|CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let context=CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:w*4,
                  space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:info),let bytes=context.data else {return nil}
        context.setFillColor(PrismChrome.rail.cgColor)
        context.fill(CGRect(x:0,y:0,width:w,height:h))
        context.scaleBy(x:scale,y:scale)
        for case let row as NavRow in doc.subviews where row.frame.intersects(region) {
            row.layoutSubtreeIfNeeded()
            guard let pixels=row.bitmapImageRepForCachingDisplay(in:row.bounds) else {continue}
            row.cacheDisplay(in:row.bounds,to:pixels)
            guard let glyphs=pixels.cgImage else {continue}
            let pos=CGPoint(x:row.frame.minX-region.minX,y:region.maxY-row.frame.maxY)
            context.draw(glyphs,in:CGRect(origin:pos,size:row.frame.size))
        }
        sample.replace(region:MTLRegionMake2D(0,0,w,h),mipmapLevel:0,withBytes:bytes,bytesPerRow:w*4)
        return sample
    }

    private func render(_ r:CGRect,amount:Float) {
        if surface == nil {surface=texture(r.size,usage:.renderTarget)}
        guard let dst=surface,let cmd=gpu.queue.makeCommandBuffer(),
              let input=strip ?? texture(CGSize(width:1,height:1),usage:.shaderRead) else {return}
        let pass=MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture=dst
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let enc=cmd.makeRenderCommandEncoder(descriptor:pass) else {return}
        var params=SIMD4<Float>(Float(r.width),Float(r.height),Float(scale),11)
        var travel=SIMD4<Float>(0,Float((r.minY-top)*scale),amount,0)
        enc.setRenderPipelineState(gpu.pipeline)
        enc.setFragmentTexture(input,index:0)
        enc.setFragmentBytes(&params,length:MemoryLayout.size(ofValue:params),index:0)
        enc.setFragmentBytes(&travel,length:MemoryLayout.size(ofValue:travel),index:1)
        enc.drawPrimitives(type:.triangle,vertexStart:0,vertexCount:3)
        enc.endEncoding()
        pending=true
        let ticket=generation
        gpu.finish(cmd,dst) { [weak self] output in
            guard let self,self.generation==ticket else {return}
            self.pending=false
            guard let output else {return}
            let result=NSImage(cgImage:output,size:r.size)
            if self.link==nil {self.resting=result}
            self.layer?.backgroundColor=nil
            self.frame=r
            self.image=result
        }
    }
}
#endif

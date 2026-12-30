#if PRISM_OPTICS
import AppKit
import MetalKit
import Synchronization

// Observe an already drawn frame. Search and the toolbar can share one
// blit while remaining independent when a panel opens, moves or closes.
public final class OpticalFrame: @unchecked Sendable {
    public let texture: MTLTexture
    private init(_ texture: MTLTexture) { self.texture = texture }
    typealias Sink = @MainActor @Sendable (OpticalFrame) -> Void
    struct Observer:Sendable {
        let rows:Int
        let receive:Sink
    }
    struct Feed:Sendable {
        let framebufferOnly:Bool
        var observers:[UUID:Observer] = [:]
    }
    static let feeds = Mutex<[ObjectIdentifier:Feed]>([:])

    static func copyIfObserved(_ drawable: CAMetalDrawable, _ buffer: MTLCommandBuffer) {
        let id = ObjectIdentifier(drawable.layer)
        guard let feed=feeds.withLock({$0[id]}) else {return}
        let src=drawable.texture
        guard !src.isFramebufferOnly else {return}
        // With only the bar present the rest of the terminal stays on the drawable.
        let height=min(src.height,feed.observers.values.map(\.rows).max() ?? 0)
        guard height>0 else {return}
        let desc=MTLTextureDescriptor.texture2DDescriptor(pixelFormat:src.pixelFormat,
            width:src.width,height:height,mipmapped:false)
        desc.usage = .shaderRead
        desc.storageMode = .private
        guard let dst = src.device.makeTexture(descriptor:desc),
              let encoder = buffer.makeBlitCommandEncoder() else {return}
        encoder.copy(from:src,sourceSlice:0,sourceLevel:0,sourceOrigin:MTLOrigin(),
                     sourceSize:MTLSize(width:src.width,height:height,depth:1),
                     to:dst,destinationSlice:0,destinationLevel:0,destinationOrigin:MTLOrigin())
        encoder.endEncoding()
        let frame = OpticalFrame(dst)
        buffer.addCompletedHandler { cmd in
            guard cmd.status == .completed else {return}
            DispatchQueue.main.async {
                for observer in feed.observers.values {observer.receive(frame)}
            }
        }
    }
}
extension TerminalView {
    @MainActor public func watchOpticalFrames(maxPixelRows:Int = .max,
        _ receive:@escaping @MainActor @Sendable (OpticalFrame)->Void) -> (@MainActor () -> Void)? {
        guard let layer = metalView?.layer as? CAMetalLayer else {return nil}
        let id=ObjectIdentifier(layer),key=UUID()
        let original=layer.framebufferOnly
        OpticalFrame.feeds.withLock { feeds in
            feeds[id,default:OpticalFrame.Feed(framebufferOnly:original)].observers[key] =
                OpticalFrame.Observer(rows:maxPixelRows,receive:receive)
        }
        layer.framebufferOnly=false
        frameDriver.markDirty()
        return { [weak layer,weak self] in
            let restore:Bool?=OpticalFrame.feeds.withLock { feeds in
                feeds[id]?.observers.removeValue(forKey:key)
                guard feeds[id]?.observers.isEmpty==true else {return nil}
                return feeds.removeValue(forKey:id)?.framebufferOnly
            }
            if let restore {layer?.framebufferOnly=restore}
            self?.frameDriver.markDirty()
        }
    }
}
#endif

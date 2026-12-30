import CoreGraphics
import Foundation
import WorkspaceKit

/// Stage coordinates are flipped, so smaller y means above the target.
enum DropZone: CaseIterable {
    case center, top, bottom, left, right

    static func at(_ point: CGPoint, in rect: CGRect) -> Self? {
        guard rect.width > 0, rect.height > 0, rect.contains(point) else { return nil }
        let x = (point.x-rect.minX)/rect.width, y = (point.y-rect.minY)/rect.height
        let horizontal = min(x,1-x), vertical = min(y,1-y)
        if min(horizontal,vertical) >= 0.25 { return .center }
        // In corners use the closest edge relative to the pane's dimensions.
        if horizontal < vertical { return x < 0.5 ? .left : .right }
        return y < 0.5 ? .top : .bottom
    }
    var before: Bool { self == .top || self == .left }
    var across: Bool { self == .left || self == .right }
}

/// Leaves follow Board.visible in traversal order. Keeping identities out of
/// the tree lets a swap or a hidden slot change without rebuilding any cuts.
indirect enum PaneTree: Codable, Equatable {
    case pane
    case split(Axis, CGFloat, PaneTree, PaneTree)
    enum Axis: String, Codable { case columns, rows }

    init(_ grid: Geometry) {
        func join(_ items: [Self], _ cuts: [CGFloat], _ axis: Axis) -> Self {
            var tree = items.last!
            for index in items.indices.dropLast().reversed() {
                let fraction = (cuts[index+1]-cuts[index]) / (1-cuts[index])
                tree = .split(axis, fraction, items[index], tree)
            }
            return tree
        }
        let columns = grid.y.map { join(Array(repeating: .pane,count:$0.count-1),$0,.rows) }
        self = join(columns,grid.x,.columns)
    }

    var count: Int {
        switch self {
        case .pane: return 1
        case let .split(_,_,a,b): return a.count + b.count
        }
    }
    var valid: Bool {
        switch self {
        case .pane: return true
        case let .split(_,fraction,a,b): return fraction > 0 && fraction < 1 && a.valid && b.valid
        }
    }
    func removing(_ index: Int) -> Self? {
        guard case let .split(axis,f,a,b) = self else { return nil }
        let n = a.count
        if index < n { return a.removing(index).map { .split(axis,f,$0,b) } ?? b }
        return b.removing(index-n).map { .split(axis,f,a,$0) } ?? a
    }
    func splitting(_ index: Int, _ axis: Axis) -> Self {
        switch self {
        case .pane: return .split(axis,0.5,.pane,.pane)
        case let .split(direction,f,a,b):
            let n = a.count
            if index < n { return .split(direction,f,a.splitting(index,axis),b) }
            return .split(direction,f,a,b.splitting(index-n,axis))
        }
    }

    // Each interior node owns one unique boundary between consecutive slots.
    private func setting(_ boundary: Int, fraction: CGFloat) -> Self {
        guard case let .split(axis,f,a,b) = self else { return self }
        let n = a.count
        if boundary == n { return .split(axis,fraction,a,b) }
        if boundary < n { return .split(axis,f,a.setting(boundary,fraction:fraction),b) }
        return .split(axis,f,a,b.setting(boundary-n,fraction:fraction))
    }

    // Include one trailing gutter in every region. Shared, pixel-rounded cuts
    // produce disjoint frames and exactly one hit area between adjacent panes.
    private var minimum: CGSize {
        switch self {
        case .pane: return CGSize(width:170+Geometry.gutter,height:Geometry.minHeight+Geometry.gutter)
        case let .split(axis,_,a,b):
            let x = a.minimum, y = b.minimum
            return axis == .columns
                ? CGSize(width:x.width+y.width,height:max(x.height,y.height))
                : CGSize(width:max(x.width,y.width),height:x.height+y.height)
        }
    }

    struct Seam {
        let handle: Geometry.Divider
        let frame: CGRect
        let boundary: Int
        let origin, length: CGFloat
        let range: ClosedRange<CGFloat>
        func cut(_ value: CGFloat) -> CGFloat {
            min(range.upperBound,max(range.lowerBound,value.rounded()))
        }
    }
    struct Layout {
        var frames: [CGRect] = []
        var seams: [Seam] = []
    }
    func layout(_ size: CGSize) -> Layout {
        let gap = Geometry.gutter
        var result = Layout()
        func visit(_ node: Self, _ region: CGRect) {
            let frame = CGRect(x:region.minX,y:region.minY,
                               width:max(1,region.width-gap),height:max(1,region.height-gap))
            guard case let .split(axis,f,a,b) = node else {
                result.frames.append(frame)
                return
            }
            let across = axis == .columns
            let start = result.frames.count, boundary = start + a.count
            let origin = across ? region.minX : region.minY
            let length = across ? region.width : region.height
            let first = across ? a.minimum.width : a.minimum.height
            let second = across ? b.minimum.width : b.minimum.height
            // When the window shrinks below the combined minimum, distribute
            // the available space between both subtrees without losing the cut.
            let scale = min(1,length/(first+second))
            let lo = (first*scale).rounded()
            let hi = max(lo,length-(second*scale).rounded())
            let offset = max(lo,min(hi,(length*f).rounded()))
            let cut = origin + offset
            let line = across ? CGRect(x:cut-gap,y:frame.minY,width:gap,height:frame.height)
                              : CGRect(x:frame.minX,y:cut-gap,width:frame.width,height:gap)
            let handle: Geometry.Divider = across ? .column(boundary) : .row(start,boundary-start)
            result.seams.append(Seam(handle:handle,frame:line,boundary:boundary,
                                    origin:origin,length:length,range:lo...hi))
            let regions = region.divided(atDistance:offset, from:across ? .minXEdge : .minYEdge)
            visit(a,regions.slice)
            visit(b,regions.remainder)
        }
        visit(self,CGRect(x:0,y:0,width:max(0,size.width)+gap,height:max(0,size.height)+gap))
        return result
    }

    func resizing(_ handle: Geometry.Divider, at point: CGPoint, size: CGSize) -> Self {
        guard let seam = layout(size).seams.first(where: { $0.handle == handle }),
              seam.range.lowerBound < seam.range.upperBound else { return self }
        let position: CGFloat
        switch handle {
        case .column: position = point.x
        case .row: position = point.y
        }
        let offset = seam.cut(position-seam.origin+Geometry.gutter/2)
        return setting(seam.boundary,fraction:offset/seam.length)
    }
}

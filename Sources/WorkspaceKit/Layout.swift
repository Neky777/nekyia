import CoreGraphics
import Foundation

package struct Geometry: Codable, Equatable {
    package static let gutter: CGFloat = 8
    package static let minHeight: CGFloat = 106
    package let rowsPerColumn: [Int]
    package var x: [CGFloat]
    package var y: [[CGFloat]]
    package init(count: Int) {
        precondition((1...20).contains(count))
        let cols = count <= 3 ? min(2, count) : Int(ceil(sqrt(Double(count))))
        let rows = (0..<cols).map { count / cols + ($0 >= cols - count % cols ? 1 : 0) }
        self.init(x: Self.evenCuts(cols), y: rows.map(Self.evenCuts))
        if count == 3 { x[1] = 0.56 }
    }

    package static func evenCuts(_ count: Int) -> [CGFloat] {
        (0...count).map { CGFloat($0) / CGFloat(count) }
    }

    package init(x: [CGFloat], y: [[CGFloat]]) {
        self.x = x
        self.y = y
        rowsPerColumn = y.map { $0.count - 1 }
    }

    package enum Divider: Equatable { case column(Int), row(Int, Int) }

    package func frames(size: CGSize) -> [CGRect] {
        let w = size.width + Self.gutter, h = size.height + Self.gutter
        return rowsPerColumn.indices.flatMap { col -> [CGRect] in
            let left = round(x[col] * w)
            let width = round(x[col+1] * w) - left - Self.gutter
            return (0..<rowsPerColumn[col]).map { row in
                let top = round(y[col][row] * h)
                let height = round(y[col][row+1] * h) - top - Self.gutter
                return CGRect(x: left, y: top, width: width, height: height)
            }
        }
    }

    package func dividers(size: CGSize) -> [(Divider, CGRect)] {
        let g = Self.gutter
        let w = size.width + g, h = size.height + g
        var list: [(Divider, CGRect)] = []
        for col in rowsPerColumn.indices {
            let left = round(x[col] * w)
            if col != 0 {
                list.append((.column(col), CGRect(x: left-g, y: 0, width: g, height: size.height)))
            }
            for row in 1..<rowsPerColumn[col] {
                let top = round(y[col][row] * h)
                list.append((.row(col, row), CGRect(x: left, y: top-g, width: round(x[col+1]*w)-left-g, height: g)))
            }
        }
        return list
    }

    package mutating func resize(_ divider: Divider, point: CGPoint, size: CGSize) {
        func clamped(_ fractions: [CGFloat], _ i: Int, _ length: CGFloat, _ coordinate: CGFloat, _ minSize: CGFloat) -> CGFloat {
            let full = length + Self.gutter
            let limit = min((minSize + Self.gutter)/full, (fractions[i+1]-fractions[i-1])/2)
            return max(fractions[i-1] + limit, min(fractions[i+1] - limit, (coordinate + Self.gutter/2)/full))
        }
        switch divider {
        case let .column(i): x[i] = clamped(x, i, size.width, point.x, 170)
        case let .row(c,i): y[c][i] = clamped(y[c], i, size.height, point.y, Self.minHeight)
        }
    }
}

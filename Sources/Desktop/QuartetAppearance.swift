import AppKit

final class ThemeSample: NSButton {
    let theme: Quartet.Theme
    init(_ theme:Quartet.Theme) {
        self.theme = theme
        super.init(frame:.zero)
        title = theme.rawValue.capitalized
        isBordered = false
        setAccessibilityLabel(title)
        setAccessibilityRole(.radioButton)
    }
    required init?(coder:NSCoder) {fatalError()}
    override func draw(_ dirtyRect:NSRect) {
        let box = CGRect(x:3,y:4,width:bounds.width-6,height:42)
        let shape = NSBezierPath(roundedRect:box,xRadius:5,yRadius:5)
        theme.chrome.setFill()
        shape.fill()
        NSColor(white:1,alpha:0.17).setStroke()
        shape.lineWidth = 0.75
        shape.stroke()
        let sample = CGRect(x:box.minX+17,y:box.minY+7,width:box.width-20,height:32)
        theme.screen.setFill()
        NSBezierPath(roundedRect:sample,xRadius:2,yRadius:2).fill()
        for i in 0..<5 {
            let y = sample.minY+4+CGFloat(i)*5
            NSColor(white:1,alpha:0.25).setFill()
            CGRect(x:box.minX+4,y:y,width:i == 1 ? 10 : 7,height:1.5).fill()
            NSColor(white:1,alpha:i == 0 ? 0.6 : 0.29).setFill()
            CGRect(x:sample.minX+4,y:y,width:(sample.width-10)*[0.65,0.9,0.5,0.75,0.3][i],height:1.5).fill()
        }
        Quartet.tint(.codex).setFill()
        CGRect(x:sample.maxX-9,y:sample.minY+4,width:5,height:1.5).fill()
        if state == .on || isHighlighted {
            PrismChrome.text.setStroke()
            NSBezierPath(roundedRect:box.insetBy(dx:-2,dy:-2),xRadius:7,yRadius:7).stroke()
        }
        let label = NSAttributedString(string:title,attributes:[.font:Prism.font(11),.foregroundColor:state == .on ? PrismChrome.text : PrismChrome.primary])
        label.draw(at:CGPoint(x:floor((bounds.width-label.size().width)/2),y:52))
    }
}

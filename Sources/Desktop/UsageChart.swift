import AppKit

/// The plot shares one time axis across all metrics. An absent reading never becomes zero.
@MainActor
final class UsageChart: Surface {
    private let ink:Paint
    private let series:UsageTrend
    private let summary:NSTextField
    private let choose = NSSegmentedControl(labels:UsageMetric.allCases.map(\.title),trackingMode:.selectOne,target:nil,action:nil)
    private let axis = DateFormatter(), detail = DateFormatter()
    private var hover:Int?
    private var metric:UsageMetric { UsageMetric(rawValue:choose.selectedSegment) ?? .tokens }
    private var tracking:NSTrackingArea?
    var onMetric:((UsageMetric)->Void)?

    init(_ series:UsageTrend, metric:UsageMetric, paint:Paint, calendar:Calendar) {
        self.ink=paint
        self.series=series
        summary = caption("",13,.medium,paint.text)
        super.init()
        for f in [axis,detail] {
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.locale = Locale(identifier: PrismLanguage.isEnglish ? "en_US" : "ru_RU")
        }
        switch series.unit {
        case .hour: axis.dateFormat="HH:mm"; detail.dateFormat="d MMM, HH:mm"
        case .month: axis.dateFormat="MMM yy"; detail.dateFormat="LLLL yyyy"
        default: axis.dateFormat="d MMM"; detail.dateFormat="d MMM yyyy"
        }
        choose.selectedSegment = metric.rawValue
        choose.segmentDistribution = .fillEqually
        choose.segmentStyle = .rounded
        choose.selectedSegmentBezelColor = paint.accent.blended(withFraction:0.5,of:.black)
        choose.controlSize = .small
        choose.font = .systemFont(ofSize:12,weight:.medium)
        if usesPrismSettings {SettingsInk.segments(choose)}
        choose.target = self
        choose.action = #selector(changed)
        choose.setAccessibilityLabel(L("Показатель графика", "Chart metric"))
        add(summary,choose)
        setAccessibilityElement(false)
        updateInfo()
    }
    required init?(coder:NSCoder) { fatalError() }
    override func layout() {
        super.layout()
        summary.frame = CGRect(x:1,y:6,width:max(1,bounds.width-300),height:21)
        choose.frame = CGRect(x:bounds.width-290,y:0,width:290,height:29)
    }
    @objc private func changed() {
        onMetric?(metric)
        hover = nil
        updateInfo()
        needsDisplay = true
    }
    private func updateInfo() {
        let bins = series.bins
        let unit = series.unit == .hour ? L("часам", "hour") : (series.unit == .month ? L("месяцам", "month") : L("дням", "day"))
        if let hover, bins.indices.contains(hover) {
            let bin = bins[hover]
            summary.stringValue = axis.string(from:bin.date) + "   ·   " + metric.detail(bin.totals)
        } else {
            summary.stringValue = L("Динамика по \(unit)", "Trend by \(unit)")
        }
        summary.setAccessibilityLabel(summary.stringValue)
        summary.toolTip = metric == .tokens ? L("Вход с учётом кеша + выход", "Input including cache + output") : L("Наведи курсор на график для точного значения", "Hover over the chart for exact values")
        if hover == nil {
            choose.setAccessibilityHelp(bins.map { detail.string(from:$0.date) + " " + metric.detail($0.totals) }.joined(separator:", "))
        }
    }
    private var plot:CGRect { CGRect(x:54,y:44,width:max(1,bounds.width-64),height:max(1,bounds.height-72)) }
    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        super.updateTrackingAreas()
        let next = NSTrackingArea(rect:.zero,options:[.activeInKeyWindow,.inVisibleRect,.mouseMoved,.mouseEnteredAndExited],owner:self)
        tracking = next
        addTrackingArea(next)
    }
    override func mouseExited(with event:NSEvent) { highlight(nil) }
    override func mouseEntered(with event:NSEvent) { mouseMoved(with:event) }
    override func mouseMoved(with event:NSEvent) {
        let p = convert(event.locationInWindow,from:nil)
        let count = series.bins.count
        guard count > 0, plot.insetBy(dx:-6,dy:-6).contains(p) else {highlight(nil);return}
        let f = min(1,max(0,(p.x - plot.minX) / plot.width))
        highlight(Int((f * CGFloat(count-1)).rounded()))
    }
    private func highlight(_ i:Int?) {
        guard hover != i else {return}
        hover=i
        updateInfo()
        needsDisplay=true
    }
    private func tick(_ value:Double) -> String {
        let scales:[(Double,String)] = [(1e12,L("Т", "T")),(1e9,"B"),(1e6,"M"),(1e3,"K")]
        let (scale,suffix) = scales.first { value >= $0.0 } ?? (1,"")
        let format = (value/scale).formatted(.number.precision(.significantDigits(1...3)))
        return (metric == .cost ? "$" : "") + format + suffix
    }
    override func draw(_ dirtyRect:NSRect) {
        super.draw(dirtyRect)
        let bins=series.bins, area=plot
        let vs=bins.map {metric.value($0.totals)}
        let top=vs.compactMap{$0}.max()
        let maxY=max(top ?? 0,metric == .cost ? 0.000001 : 1)
        let divisions = metric == .records && maxY < 3 ? max(1,Int(maxY)) : 3
        let rawStep = maxY / Double(divisions)
        let unit = pow(10.0,floor(log10(rawStep)))
        let step = (rawStep/unit*2).rounded(.up)*unit/2
        let peak = (metric == .cost ? step : ceil(step)) * Double(divisions)
        let pitch = area.width / CGFloat(max(1,bins.count-1))
        let pixel:CGFloat = 1/(window?.backingScaleFactor ?? 2)
        func x(_ index:Int) -> CGFloat {bins.count == 1 ? area.midX : area.minX + CGFloat(index)*pitch}
        func y(_ value:Double) -> CGFloat {area.maxY - area.height*CGFloat(value/peak)}
        func text(_ s:String,_ x:CGFloat,_ y:CGFloat,_ align:CGFloat = 0.5,active:Bool = false) {
            let a:[NSAttributedString.Key:Any] = [.font:NSFont.monospacedDigitSystemFont(ofSize:11,weight:.regular),
                 .foregroundColor:active ? ink.text : ink.secondary]
            let w=(s as NSString).size(withAttributes:a).width
            (s as NSString).draw(at:NSPoint(x:min(max(0,x-w*align),bounds.width-w),y:y),withAttributes:a)
        }
        for j in 0...divisions {
            let f = CGFloat(j)/CGFloat(divisions)
            let y = round(area.maxY - area.height*f)
            ink.text.withAlphaComponent(j == 0 ? 0.25 : 0.115).setFill()
            CGRect(x:area.minX,y:y,width:area.width,height:pixel).fill()
            if top != nil { text(tick(peak*Double(f)),area.minX-11,y-7,1) }
        }
        // At most seven evenly spaced dates, including both ends.
        let intervals = min(6,max(0,bins.count-1))
        for mark in 0...intervals where !bins.isEmpty {
            let i = Int((Double(mark*(bins.count-1))/Double(max(1,intervals))).rounded())
            text(axis.string(from:bins[i].date),x(i),area.maxY+8,active:hover==i)
        }
        let curve = NSBezierPath()
        curve.lineWidth = 1.8
        curve.lineCapStyle = .round
        curve.lineJoinStyle = .round
        let controls = UsageCurve.controls(vs)
        for i in vs.indices {
            guard let value = vs[i] else {continue}
            let point = NSPoint(x:x(i),y:y(value))
            if i == 0 || controls[i-1] == nil {curve.move(to:point)}
            if i < controls.count, let c = controls[i], let next = vs[i+1] {
                curve.curve(to:NSPoint(x:x(i+1),y:y(next)),
                            controlPoint1:NSPoint(x:x(i)+pitch/3,y:y(c.first)),
                            controlPoint2:NSPoint(x:x(i+1)-pitch/3,y:y(c.second)))
            } else if i == 0 || controls[i-1] == nil {
                // A single known measurement is a point, not a day of zeroes.
                ink.text.setFill()
                NSBezierPath(ovalIn:CGRect(x:point.x-2,y:point.y-2,width:4,height:4)).fill()
            }
        }
        let lineInk = isPrism ? NSColor.white : ink.text
        lineInk.setStroke()
        curve.stroke()
        if let i = hover, vs.indices.contains(i) {
            ink.text.withAlphaComponent(0.28).setFill()
            CGRect(x:x(i),y:area.minY,width:pixel,height:area.height).fill()
            if let value = vs[i] {
                let ring = CGRect(x:x(i)-4,y:y(value)-4,width:8,height:8)
                ink.solid.setFill()
                NSBezierPath(ovalIn:ring.insetBy(dx:-1.5,dy:-1.5)).fill()
                lineInk.setFill()
                NSBezierPath(ovalIn:ring).fill()
            }
        }
        if top == nil {
            text(metric == .cost ? L("Нет цен для выбранных записей", "No prices for the selected records") : L("Нет данных за период", "No data for this period"),area.midX,area.midY-7,active:true)
        }
    }
}

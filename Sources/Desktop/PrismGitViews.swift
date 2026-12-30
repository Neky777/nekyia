import AppKit

enum PrismGitFormat {
    private static let commitEn = formatter(locale: "en_US", format: "MMM d, HH:mm")
    private static let commitRu = formatter(locale: "ru_RU", format: "d MMM, HH:mm")
    private static let timeEn = formatter(locale: "en_US", format: "HH:mm:ss")
    private static let timeRu = formatter(locale: "ru_RU", format: "HH:mm:ss")

    private static func formatter(locale: String, format: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateFormat = format
        return formatter
    }

    static func commitDate(_ commit: PrismGitCommit) -> String {
        guard let date = commit.date else {
            return String(commit.dateText.prefix(10))
        }
        return (PrismLanguage.isEnglish ? commitEn : commitRu).string(from: date)
    }

    static func time(_ date: Date) -> String {
        (PrismLanguage.isEnglish ? timeEn : timeRu).string(from: date)
    }
}

@MainActor
final class PrismGitButton: NSButton {
    private let fire: () -> Void
    private let ink: NSColor
    private let symbol: String?
    private var label: String
    private var hovered = false
    private var tracking: NSTrackingArea?

    init(_ title: String, symbol: String? = nil, ink: NSColor,
         action: @escaping () -> Void) {
        self.label = title
        self.ink = ink
        self.symbol = symbol
        self.fire = action
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = PrismChrome.radius
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        isBordered = false
        focusRingType = .default
        imageScaling = .scaleNone
        if let symbol {
            image = glyph(symbol, size: 16, weight: .medium)
            imagePosition = .imageLeading
        }
        target = self
        self.action = #selector(invoke)
        toolTip = title
        setAccessibilityLabel(title)
        updateAppearance()
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isEnabled: Bool {
        didSet { updateAppearance() }
    }

    override var isHighlighted: Bool {
        didSet { updateAppearance() }
    }

    func updateTitle(_ value: String) {
        guard label != value else { return }
        label = value
        toolTip = value
        setAccessibilityLabel(value)
        updateAppearance()
    }

    private func updateAppearance() {
        let active = isEnabled
        let fill: NSColor
        if !active { fill = .clear }
        else if isHighlighted { fill = PrismChrome.pressed }
        else if hovered { fill = PrismChrome.chosen }
        else { fill = PrismChrome.control }
        PrismMotion.fill(self,fill)
        layer?.borderColor = (active ? (hovered || isHighlighted ? PrismChrome.line : PrismChrome.hair) : PrismChrome.hair).cgColor
        let color = active ? ink : PrismChrome.muted
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        paragraph.lineBreakMode = .byTruncatingTail
        title = label
        attributedTitle = NSAttributedString(string: label, attributes: [
            .font: Prism.font(13, .medium),
            .foregroundColor: color,
            .paragraphStyle: paragraph
        ])
        contentTintColor = color
    }

    @objc private func invoke() { fire() }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        super.updateTrackingAreas()
        tracking = NSTrackingArea(rect: .zero,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self)
        addTrackingArea(tracking!)
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateAppearance()
    }
}

@MainActor
final class PrismGitSectionCell: Surface {
    private let label: NSTextField

    init(title: String, paint: Paint) {
        label = caption(title, 12, .medium, PrismChrome.muted)
        super.init(0)
        add(label)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        label.frame = CGRect(x: 12, y: 8, width: max(0, bounds.width - 24), height: 16)
    }
}

@MainActor
final class PrismGitChangeCell: Surface {
    private let paint: Paint
    private let badge = Surface(5)
    private let badgeLabel: NSTextField
    private let pathLabel: NSTextField
    private let detailLabel: NSTextField
    private let viewButton: Tool

    init(entry: PrismGitFileEntry, viewed: Bool, paint: Paint, onToggleViewed: @escaping () -> Void) {
        self.paint = paint
        badgeLabel = caption(entry.kind.symbol, 11, .medium, viewed ? PrismChrome.muted : PrismChrome.text)
        let displayPath = entry.change.displayPath
        pathLabel = caption(displayPath, 13, .medium, viewed ? PrismChrome.secondary : PrismChrome.text)
        var detail = entry.side.title + " · " + entry.kind.title
        if let original = entry.change.originalPath, !original.isEmpty, original != entry.change.path {
            detail += L(" · из ", " · from ") + original
        }
        detailLabel = caption(detail, 12, .regular, viewed ? PrismChrome.muted : PrismChrome.secondary)
        viewButton = Tool("eye",
                          viewed ? L("Снять отметку просмотренного", "Unmark as viewed") : L("Отметить просмотренным", "Mark as viewed"),
                          PrismChrome.secondary,
                          size: 16) { onToggleViewed() }
        super.init(0)
        badgeLabel.alignment = .center
        pathLabel.lineBreakMode = .byTruncatingMiddle
        pathLabel.toolTip = displayPath
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.toolTip = detail
        badge.layer?.cornerRadius = PrismChrome.radius
        badge.layer?.backgroundColor = (viewed ? PrismChrome.bar : entry.side == .staged ? PrismChrome.chosen : PrismChrome.hover).cgColor
        badge.layer?.borderWidth = 1
        badge.layer?.borderColor = (viewed ? PrismChrome.hair : entry.side == .staged ? PrismChrome.line : PrismChrome.hair).cgColor
        viewButton.styleToolbar(primary: viewed)
        viewButton.held = viewed
        badge.add(badgeLabel)
        add(badge, pathLabel, detailLabel, viewButton)
        setAccessibilityElement(false)
        setAccessibilityLabel((viewed ? L("Просмотрено. ", "Viewed. ") : "") + detail + ". " + displayPath)
        toolTip = detail + "\n" + displayPath
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let h = bounds.height
        let badgeSize: CGFloat = 22
        badge.frame = CGRect(x: 10, y: floor((h - badgeSize) / 2), width: badgeSize, height: badgeSize)
        badgeLabel.frame = CGRect(x: 0, y: floor((badgeSize - 15) / 2), width: badgeSize, height: 15)
        let textX = badge.frame.maxX + 9
        let textWidth = max(0, bounds.width - textX - 38)
        pathLabel.frame = CGRect(x: textX, y: 4, width: textWidth, height: 18)
        detailLabel.frame = CGRect(x: textX, y: 22, width: textWidth, height: 16)
        viewButton.frame = CGRect(x: bounds.width - 36, y: floor((h - 28) / 2), width: 28, height: 28)
    }
}

@MainActor
final class PrismGitCommitCell: Surface {
    private let subjectLabel: NSTextField
    private let detailLabel: NSTextField

    init(commit: PrismGitCommit, isHead: Bool, paint: Paint) {
        let subject = (commit.isMerge ? L("Слияние · ", "Merge · ") : "") + commit.subject
        subjectLabel = caption(subject, 13, .medium, PrismChrome.text)
        var detail = (isHead ? "HEAD · " : "") + commit.shortHash
        if !commit.author.isEmpty { detail += " · " + commit.author }
        let date = PrismGitFormat.commitDate(commit)
        if !date.isEmpty { detail += " · " + date }
        detailLabel = caption(detail, 12, .regular, PrismChrome.secondary)
        super.init(0)
        subjectLabel.lineBreakMode = .byTruncatingTail
        subjectLabel.toolTip = commit.subject
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.toolTip = detail
        add(subjectLabel, detailLabel)
        setAccessibilityLabel(subject + ". " + detail)
        toolTip = commit.subject + "\n" + detail
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        subjectLabel.frame = CGRect(x: 12, y: 5, width: max(0, bounds.width - 24), height: 18)
        detailLabel.frame = CGRect(x: 12, y: 23, width: max(0, bounds.width - 24), height: 16)
    }
}

// Draws only the visible diff rows. Keeping one custom view instead of one
// NSView per line makes long diffs cheap and lets the whole row carry the
// addition/deletion tint.
@MainActor
final class PrismGitDiffView: Surface {
    private let paint: Paint
    private let codeFont: NSFont
    private let boldFont: NSFont
    private let backgroundColor: NSColor
    private let rowHeight: CGFloat = 18
    private let topPadding: CGFloat = 6
    private let bottomPadding: CGFloat = 10
    private let leftPadding: CGFloat = 10
    private let numberWidth: CGFloat = 40
    private let numberGap: CGFloat = 4
    private let signWidth: CGFloat = 16
    private let signGap: CGFloat = 6
    private let codeGap: CGFloat = 8
    private var codeX: CGFloat = 0
    private var charWidth: CGFloat = 7
    private var maxCharacters: Int = 0

    private var diff: PrismGitDiff = .empty
    private var rows: [PrismGitDiffLine] = []

    init(paint: Paint, backgroundColor: NSColor) {
        self.paint = paint
        self.backgroundColor = backgroundColor
        if Prism.monospaced {
            codeFont = Prism.font(12, .regular)
            boldFont = Prism.font(12, .semibold)
        } else {
            codeFont = .monospacedSystemFont(ofSize: 12, weight: .regular)
            boldFont = .monospacedSystemFont(ofSize: 12, weight: .semibold)
        }
        super.init(0)
        codeX = leftPadding + numberWidth + numberGap + numberWidth + signGap + signWidth + codeGap
        charWidth = ("M" as NSString).size(withAttributes: [.font: codeFont]).width
        if charWidth < 1 { charWidth = 7 }
    }

    required init?(coder: NSCoder) { fatalError() }

    var contentHeight: CGFloat {
        topPadding + CGFloat(max(1, rows.count)) * rowHeight + bottomPadding
    }

    var preferredWidth: CGFloat {
        let characters = min(maxCharacters, 4000)
        return codeX + CGFloat(characters) * charWidth + 24
    }

    func setDiff(_ value: PrismGitDiff) {
        diff = value
        rows = value.lines
        var longest = 0
        for line in rows {
            if line.text.count > longest { longest = line.text.count }
        }
        maxCharacters = longest
        needsDisplay = true
    }

    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        backgroundColor.setFill()
        bounds.fill()
        guard !rows.isEmpty, rowHeight > 0 else { return }

        let first = max(0, Int(floor((dirtyRect.minY - topPadding) / rowHeight)))
        let last = min(rows.count - 1, Int(ceil((dirtyRect.maxY - topPadding) / rowHeight)))
        guard first <= last else { return }

        for index in first...last {
            let line = rows[index]
            let y = topPadding + CGFloat(index) * rowHeight
            switch line.kind {
            case .addition:
                paint.text.withAlphaComponent(0.075).setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: rowHeight).fill()
            case .deletion:
                paint.text.withAlphaComponent(0.04).setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: rowHeight).fill()
            case .hunkHeader:
                paint.text.withAlphaComponent(0.035).setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: rowHeight).fill()
            case .fileHeader:
                paint.text.withAlphaComponent(0.05).setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: rowHeight).fill()
                paint.text.withAlphaComponent(0.10).setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: 1).fill()
            default:
                break
            }

            switch line.kind {
            case .context, .addition, .deletion:
                drawNumber(line.oldNumber, rightX: leftPadding + numberWidth, y: y)
                drawNumber(line.newNumber, rightX: leftPadding + numberWidth + numberGap + numberWidth, y: y)
                let signX = leftPadding + numberWidth + numberGap + numberWidth + signGap
                let marker: String
                let markerColor: NSColor
                let textColor: NSColor
                switch line.kind {
                case .addition:
                    marker = "+"
                    markerColor = paint.text
                    textColor = paint.text
                case .deletion:
                    marker = "−"
                    markerColor = paint.secondary
                    textColor = paint.text.withAlphaComponent(0.78)
                default:
                    marker = " "
                    markerColor = paint.secondary
                    textColor = paint.text.withAlphaComponent(0.88)
                }
                drawText(marker, at: CGPoint(x: signX + 3, y: y + 2),
                         font: codeFont, color: markerColor)
                drawText(line.text, at: CGPoint(x: codeX, y: y + 2),
                         font: codeFont, color: textColor)

            case .hunkHeader:
                drawText(line.text, at: CGPoint(x: leftPadding, y: y + 2),
                         font: boldFont, color: paint.secondary)

            case .fileHeader:
                drawText(line.text, at: CGPoint(x: leftPadding, y: y + 2),
                         font: boldFont, color: paint.text)

            case .meta, .noNewline, .binary, .note:
                drawText(line.text, at: CGPoint(x: leftPadding, y: y + 2),
                         font: codeFont, color: paint.secondary)
            }
        }
    }

    private func drawNumber(_ number: Int?, rightX: CGFloat, y: CGFloat) {
        guard let number else { return }
        let text = String(number)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: codeFont,
            .foregroundColor: paint.secondary.withAlphaComponent(0.72)
        ]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: rightX - size.width, y: y + 2), withAttributes: attributes)
    }

    private func drawText(_ text: String, at point: CGPoint, font: NSFont, color: NSColor) {
        guard !text.isEmpty else { return }
        (text as NSString).draw(at: point, withAttributes: [.font: font, .foregroundColor: color])
    }
}

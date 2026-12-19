import Cocoa

@MainActor
protocol CaptureToolbarDelegate: AnyObject {
    func toolbarDidSelectTool(_ tool: CutloTool?)
    func toolbarDidChangeColor(_ color: NSColor)
    func toolbarDidChangeThickness(_ thickness: StrokeThickness)
    func toolbarDidChangeShapeStyle(_ style: ShapeStyle)
    func toolbarDidChangeMarkStyle(_ style: MarkStyle)
    func toolbarDidChangeLineStyle(_ style: LineDrawStyle)
    func toolbarDidChangeRedactStyle(_ style: RedactStyle)
    func toolbarDidClickAutoRedact()
    func toolbarDidClickUndo()
    func toolbarDidClickSave()
    func toolbarDidClickConfirm()
}

/// Self-explanatory, ultra-clean floating toolbar that automatically follows
/// macOS Light / Dark appearance:
/// - Main bar: `[圈选] [标记] [划线] [打码]  |  ● ● ● ● ●  [撤销]  |  [保存] [✓ 完成]`
/// - Context sub-bar (only when a tool is active):
///   - For 打码: `[防破马赛克 | 纯色块]  ·  [✨ 自动识别敏感信息]`
///   - For 圈选/标记/划线: 2 sub-style choices + `[细 | 中 | 粗]`
@MainActor
final class CaptureToolbarView: NSView {

    weak var delegate: CaptureToolbarDelegate?

    static let skyBlue = NSColor(srgbRed: 0.12, green: 0.56, blue: 1.00, alpha: 1.0)

    static let palette: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1.0), // Red
        NSColor(srgbRed: 1.00, green: 0.60, blue: 0.00, alpha: 1.0), // Amber
        NSColor(srgbRed: 0.12, green: 0.56, blue: 1.00, alpha: 1.0), // Sky Blue
        NSColor(srgbRed: 0.18, green: 0.78, blue: 0.34, alpha: 1.0), // Green
        NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 1.0), // Ink Black
    ]

    private(set) var selectedTool: CutloTool? = nil
    private(set) var selectedColorIndex: Int = 0
    private(set) var thickness: StrokeThickness = .medium
    private(set) var shapeStyle: ShapeStyle = .rectangle
    private(set) var markStyle: MarkStyle = .arrow
    private(set) var lineStyle: LineDrawStyle = .straight
    private(set) var redactStyle: RedactStyle = .antiAIMosaic

    var selectedColor: NSColor { Self.palette[selectedColorIndex] }

    private let mainCard = ToolbarCardView()
    private let subCard = ToolbarCardView()

    private var toolButtons: [CutloTool: PillButton] = [:]
    private var colorDots: [ColorDotButton] = []
    private var undoButton: PillButton!
    private var autoRedactButton: PillButton?
    private var autoRedactStatus: String = "✨ 自动识别敏感信息"
    private var isAutoRedacting: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        addSubview(mainCard)
        addSubview(subCard)
        rebuild()
    }

    required init?(coder: NSCoder) { fatalError() }

    // Prevent clicks on toolbar background from leaking through to the capture canvas.
    override func mouseDown(with event: NSEvent) {}
    override func rightMouseDown(with event: NSEvent) {}
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    func setUndoEnabled(_ enabled: Bool) {
        undoButton?.isEnabledState = enabled
    }

    func selectTool(_ tool: CutloTool?) {
        selectedTool = tool
        rebuild()
    }

    func setAutoRedactProgress(scanning: Bool, statusText: String? = nil) {
        isAutoRedacting = scanning
        if let statusText {
            autoRedactStatus = statusText
        } else if scanning {
            autoRedactStatus = "正在识别敏感信息…"
        } else {
            autoRedactStatus = "✨ 自动识别敏感信息"
        }
        rebuild()
    }

    func rebuild() {
        mainCard.subviews.forEach { $0.removeFromSuperview() }
        subCard.subviews.forEach { $0.removeFromSuperview() }
        toolButtons.removeAll()
        colorDots.removeAll()
        autoRedactButton = nil

        let mainH: CGFloat = 38
        let pad: CGFloat = 6
        var x: CGFloat = pad

        // 1. 4 Core Plain-Chinese Tools
        for tool in CutloTool.allCases {
            let btn = PillButton(
                title: tool.title,
                sfSymbol: tool.sfSymbol,
                isActive: selectedTool == tool,
                tint: nil
            ) { [weak self] in
                guard let self else { return }
                let next: CutloTool? = (self.selectedTool == tool) ? nil : tool
                self.selectedTool = next
                if next == .redact {
                    self.autoRedactStatus = "✨ 自动识别敏感信息"
                }
                self.rebuild()
                self.delegate?.toolbarDidSelectTool(next)
            }
            btn.frame.origin = NSPoint(x: x, y: (mainH - btn.frame.height) / 2)
            mainCard.addSubview(btn)
            toolButtons[tool] = btn
            x += btn.frame.width + 3
        }

        x = addDivider(to: mainCard, at: x + 3, barHeight: mainH) + 4

        // 2. 5 Quick Color Dots + Undo
        for (idx, col) in Self.palette.enumerated() {
            let dot = ColorDotButton(color: col, isSelected: idx == selectedColorIndex) { [weak self] in
                guard let self else { return }
                self.selectedColorIndex = idx
                self.rebuild()
                self.delegate?.toolbarDidChangeColor(col)
            }
            dot.frame.origin = NSPoint(x: x, y: (mainH - dot.frame.height) / 2)
            mainCard.addSubview(dot)
            colorDots.append(dot)
            x += dot.frame.width + 4
        }

        let undo = PillButton(title: nil, sfSymbol: "arrow.uturn.backward", isActive: false, tint: nil, toolTip: "撤销 (⌘Z)") { [weak self] in
            self?.delegate?.toolbarDidClickUndo()
        }
        undo.frame.origin = NSPoint(x: x + 2, y: (mainH - undo.frame.height) / 2)
        mainCard.addSubview(undo)
        undoButton = undo
        x += undo.frame.width + 5

        x = addDivider(to: mainCard, at: x + 1, barHeight: mainH) + 4

        // 3. Save & Confirm (保存 / ✓ 完成)
        let saveBtn = PillButton(
            title: "保存",
            sfSymbol: "square.and.arrow.down",
            isActive: false,
            tint: nil,
            toolTip: "保存最高分辨率原图到本地 (⌘S)"
        ) { [weak self] in
            self?.delegate?.toolbarDidClickSave()
        }
        saveBtn.frame.origin = NSPoint(x: x, y: (mainH - saveBtn.frame.height) / 2)
        mainCard.addSubview(saveBtn)
        x += saveBtn.frame.width + 4

        let doneBtn = PillButton(
            title: "完成",
            sfSymbol: "checkmark",
            isActive: false,
            tint: Self.skyBlue,
            isProminent: true,
            toolTip: "复制最高分辨率原图到剪贴板 (Enter)"
        ) { [weak self] in
            self?.delegate?.toolbarDidClickConfirm()
        }
        doneBtn.frame.origin = NSPoint(x: x, y: (mainH - doneBtn.frame.height) / 2)
        mainCard.addSubview(doneBtn)
        x += doneBtn.frame.width + pad

        let mainW = x
        mainCard.frame.size = NSSize(width: mainW, height: mainH)

        // 4. Context Sub-Card (shown ONLY when a tool is selected)
        if let activeTool = selectedTool {
            subCard.isHidden = false
            let subH: CGFloat = 34
            var sx: CGFloat = 6

            switch activeTool {
            case .shape:
                sx = addSubChoice(to: subCard, x: sx, h: subH, title: "矩形", active: shapeStyle == .rectangle) { [weak self] in
                    self?.shapeStyle = .rectangle; self?.rebuild(); self?.delegate?.toolbarDidChangeShapeStyle(.rectangle)
                }
                sx = addSubChoice(to: subCard, x: sx, h: subH, title: "椭圆", active: shapeStyle == .ellipse) { [weak self] in
                    self?.shapeStyle = .ellipse; self?.rebuild(); self?.delegate?.toolbarDidChangeShapeStyle(.ellipse)
                }
                sx = addDivider(to: subCard, at: sx + 3, barHeight: subH) + 4
                sx = addThicknessChoices(to: subCard, x: sx, h: subH)

            case .mark:
                sx = addSubChoice(to: subCard, x: sx, h: subH, title: "箭头", active: markStyle == .arrow) { [weak self] in
                    self?.markStyle = .arrow; self?.rebuild(); self?.delegate?.toolbarDidChangeMarkStyle(.arrow)
                }
                sx = addSubChoice(to: subCard, x: sx, h: subH, title: "荧光笔", active: markStyle == .highlighter) { [weak self] in
                    self?.markStyle = .highlighter; self?.rebuild(); self?.delegate?.toolbarDidChangeMarkStyle(.highlighter)
                }
                sx = addDivider(to: subCard, at: sx + 3, barHeight: subH) + 4
                sx = addThicknessChoices(to: subCard, x: sx, h: subH)

            case .line:
                sx = addSubChoice(to: subCard, x: sx, h: subH, title: "直线", active: lineStyle == .straight) { [weak self] in
                    self?.lineStyle = .straight; self?.rebuild(); self?.delegate?.toolbarDidChangeLineStyle(.straight)
                }
                sx = addSubChoice(to: subCard, x: sx, h: subH, title: "画笔", active: lineStyle == .freehand) { [weak self] in
                    self?.lineStyle = .freehand; self?.rebuild(); self?.delegate?.toolbarDidChangeLineStyle(.freehand)
                }
                sx = addDivider(to: subCard, at: sx + 3, barHeight: subH) + 4
                sx = addThicknessChoices(to: subCard, x: sx, h: subH)

            case .redact:
                sx = addSubChoice(to: subCard, x: sx, h: subH, title: "防破马赛克", active: redactStyle == .antiAIMosaic) { [weak self] in
                    self?.redactStyle = .antiAIMosaic; self?.rebuild(); self?.delegate?.toolbarDidChangeRedactStyle(.antiAIMosaic)
                }
                sx = addSubChoice(to: subCard, x: sx, h: subH, title: "纯色遮挡", active: redactStyle == .solidBlock) { [weak self] in
                    self?.redactStyle = .solidBlock; self?.rebuild(); self?.delegate?.toolbarDidChangeRedactStyle(.solidBlock)
                }
                sx = addDivider(to: subCard, at: sx + 3, barHeight: subH) + 4

                let autoBtn = PillButton(
                    title: autoRedactStatus,
                    sfSymbol: isAutoRedacting ? "hourglass" : "wand.and.stars",
                    isActive: false,
                    tint: Self.skyBlue
                ) { [weak self] in
                    guard let self, !self.isAutoRedacting else { return }
                    self.delegate?.toolbarDidClickAutoRedact()
                }
                autoBtn.isEnabledState = !isAutoRedacting
                autoBtn.frame.origin = NSPoint(x: sx, y: (subH - autoBtn.frame.height) / 2)
                subCard.addSubview(autoBtn)
                autoRedactButton = autoBtn
                sx += autoBtn.frame.width + 2
            }

            let subW = sx + 4
            subCard.frame.size = NSSize(width: subW, height: subH)

            let totalW = max(mainW, subW)
            let totalH = mainH + 4 + subH
            frame.size = NSSize(width: totalW, height: totalH)
            // Right-align both cards within container bounds (mainCard on top, subCard below)
            mainCard.frame.origin = NSPoint(x: totalW - mainW, y: subH + 4)
            subCard.frame.origin = NSPoint(x: totalW - subW, y: 0)
        } else {
            subCard.isHidden = true
            frame.size = NSSize(width: mainW, height: mainH)
            mainCard.frame.origin = .zero
        }

        needsDisplay = true
    }

    private func addSubChoice(to card: NSView, x: CGFloat, h: CGFloat, title: String, active: Bool, action: @escaping () -> Void) -> CGFloat {
        let btn = PillButton(title: title, sfSymbol: nil, isActive: active, tint: nil, compact: true, onClick: action)
        btn.frame.origin = NSPoint(x: x, y: (h - btn.frame.height) / 2)
        card.addSubview(btn)
        return x + btn.frame.width + 3
    }

    private func addThicknessChoices(to card: NSView, x: CGFloat, h: CGFloat) -> CGFloat {
        var cur = x
        for t in StrokeThickness.allCases {
            cur = addSubChoice(to: card, x: cur, h: h, title: t.title, active: thickness == t) { [weak self] in
                self?.thickness = t; self?.rebuild(); self?.delegate?.toolbarDidChangeThickness(t)
            }
        }
        return cur
    }

    private func addDivider(to card: NSView, at x: CGFloat, barHeight: CGFloat) -> CGFloat {
        let div = DividerLineView(frame: NSRect(x: x, y: 8, width: 1, height: barHeight - 16))
        card.addSubview(div)
        return x + 4
    }
}

// MARK: - Adaptive Light/Dark Card & Controls

private final class ToolbarCardView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let bg = isDark
            ? NSColor(srgbRed: 0.14, green: 0.15, blue: 0.17, alpha: 0.96)
            : NSColor(srgbRed: 0.98, green: 0.98, blue: 0.99, alpha: 0.97)
        let border = isDark
            ? NSColor.white.withAlphaComponent(0.15)
            : NSColor.black.withAlphaComponent(0.13)

        let path = NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8)
        bg.setFill()
        path.fill()

        let strokePath = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 7.5, yRadius: 7.5)
        strokePath.lineWidth = 1.0
        border.setStroke()
        strokePath.stroke()
    }
}

private final class DividerLineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.labelColor.withAlphaComponent(0.16).setFill()
        bounds.fill()
    }
}

private final class ColorDotButton: NSView {
    private let color: NSColor
    private let isSelected: Bool
    private let onClick: () -> Void

    init(color: NSColor, isSelected: Bool, onClick: @escaping () -> Void) {
        self.color = color
        self.isSelected = isSelected
        self.onClick = onClick
        super.init(frame: NSRect(x: 0, y: 0, width: 20, height: 20))
    }

    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected {
            let ring = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1))
            ring.lineWidth = 1.8
            CaptureToolbarView.skyBlue.setStroke()
            ring.stroke()
        }
        let inner = bounds.insetBy(dx: isSelected ? 4.2 : 3.2, dy: isSelected ? 4.2 : 3.2)
        let dot = NSBezierPath(ovalIn: inner)
        color.setFill()
        dot.fill()
        NSColor.labelColor.withAlphaComponent(0.22).setStroke()
        dot.lineWidth = 0.6
        dot.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        onClick()
    }
}

private final class PillButton: NSView {
    private let titleText: String?
    private let sfSymbol: String?
    private let isActive: Bool
    private let customTint: NSColor?
    private let isProminent: Bool
    private let onClick: () -> Void
    private var isHovered = false
    private var tracking: NSTrackingArea?

    var isEnabledState: Bool = true {
        didSet { needsDisplay = true }
    }

    init(
        title: String?,
        sfSymbol: String?,
        isActive: Bool,
        tint: NSColor?,
        isProminent: Bool = false,
        compact: Bool = false,
        toolTip: String? = nil,
        onClick: @escaping () -> Void
    ) {
        self.titleText = title
        self.sfSymbol = sfSymbol
        self.isActive = isActive
        self.customTint = tint
        self.isProminent = isProminent
        self.onClick = onClick

        let h: CGFloat = compact ? 24 : 28
        let font = NSFont.systemFont(ofSize: compact ? 11.5 : 12.5, weight: .medium)
        var w: CGFloat = 0
        if sfSymbol != nil { w += 16 }
        if let t = title {
            let tw = ceil((t as NSString).size(withAttributes: [.font: font]).width)
            w += (sfSymbol != nil ? 4 : 0) + tw
        }
        w = max(compact ? 26 : 28, w + (compact ? 14 : 16))

        super.init(frame: NSRect(x: 0, y: 0, width: w, height: h))
        self.toolTip = toolTip
    }

    required init?(coder: NSCoder) { fatalError() }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) { isHovered = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovered = false; needsDisplay = true }

    override func mouseDown(with event: NSEvent) {
        guard isEnabledState else { return }
        onClick()
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius: CGFloat = 6
        if isActive {
            CaptureToolbarView.skyBlue.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        } else if isProminent, let c = customTint {
            c.withAlphaComponent(isHovered ? 0.92 : 1.0).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        } else if isHovered && isEnabledState {
            NSColor.labelColor.withAlphaComponent(0.10).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
        }

        let fgColor: NSColor
        if isActive || isProminent {
            fgColor = .white
        } else if let c = customTint {
            fgColor = isEnabledState ? c : c.withAlphaComponent(0.4)
        } else {
            fgColor = isEnabledState ? .labelColor : .tertiaryLabelColor
        }

        let font = NSFont.systemFont(ofSize: bounds.height <= 25 ? 11.5 : 12.5, weight: .medium)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: fgColor]
        let textSize = titleText.map { ($0 as NSString).size(withAttributes: attrs) } ?? .zero

        var contentW: CGFloat = 0
        var iconImg: NSImage? = nil
        if let sym = sfSymbol,
           let base = NSImage(systemSymbolName: sym, accessibilityDescription: titleText) {
            let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
            iconImg = base.withSymbolConfiguration(cfg) ?? base
            contentW += 15
        }
        if titleText != nil {
            if iconImg != nil { contentW += 4 }
            contentW += textSize.width
        }

        var curX = round((bounds.width - contentW) / 2)
        if let img = iconImg {
            let iconRect = NSRect(x: curX, y: round((bounds.height - img.size.height) / 2), width: img.size.width, height: img.size.height)
            let tinted = NSImage(size: img.size, flipped: false) { r in
                img.draw(in: r)
                fgColor.setFill()
                r.fill(using: .sourceAtop)
                return true
            }
            tinted.draw(in: iconRect)
            curX += 15 + 4
        }
        if let t = titleText {
            let ty = round((bounds.height - textSize.height) / 2)
            (t as NSString).draw(at: NSPoint(x: curX, y: ty), withAttributes: attrs)
        }
    }
}

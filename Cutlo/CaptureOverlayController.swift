import Carbon
import Cocoa
import UniformTypeIdentifiers

@MainActor
protocol CaptureSessionCoordinator: AnyObject {
    func overlayDidBeginSelection(_ activeController: CaptureOverlayController)
    func overlayDidCopyAndFinish(image: NSImage, pngData: Data)
    func overlayDidRequestSave(image: NSImage, pngData: Data, from controller: CaptureOverlayController)
    func overlayDidCancelCapture()
}

private final class OverlayPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

@MainActor
final class CaptureOverlayController {

    weak var coordinator: CaptureSessionCoordinator?
    let snapshot: ScreenSnapshot
    let regionDetector: SmartRegionDetector

    private let panel: OverlayPanel
    let overlayView: CaptureOverlayView

    init(snapshot: ScreenSnapshot, regionDetector: SmartRegionDetector) {
        self.snapshot = snapshot
        self.regionDetector = regionDetector

        let screenFrame = snapshot.screen.frame
        let p = OverlayPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .screenSaver
        p.isOpaque = true
        p.backgroundColor = .black
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.acceptsMouseMovedEvents = true

        let view = CaptureOverlayView(
            frame: NSRect(origin: .zero, size: screenFrame.size),
            snapshot: snapshot,
            regionDetector: regionDetector
        )
        view.autoresizingMask = [.width, .height]
        p.contentView = view

        self.panel = p
        self.overlayView = view

        view.onSelectionStarted = { [weak self] in
            guard let self else { return }
            self.coordinator?.overlayDidBeginSelection(self)
        }
        view.onConfirmCopy = { [weak self] img, png in
            self?.coordinator?.overlayDidCopyAndFinish(image: img, pngData: png)
        }
        view.onRequestSave = { [weak self] img, png in
            guard let self else { return }
            self.coordinator?.overlayDidRequestSave(image: img, pngData: png, from: self)
        }
        view.onCancel = { [weak self] in
            self?.coordinator?.overlayDidCancelCapture()
        }
    }

    func present() {
        overlayView.prepareForPresentation()
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(overlayView)
        NSCursor.crosshair.set()
    }

    func setTemporarilyHidden(_ hidden: Bool) {
        if hidden {
            panel.orderOut(nil)
        } else {
            panel.makeKeyAndOrderFront(nil)
            panel.makeFirstResponder(overlayView)
        }
    }

    func clearSelectionFromSibling() {
        overlayView.resetToIdle()
    }

    func tearDown() {
        panel.orderOut(nil)
        panel.close()
    }
}

// MARK: - CaptureOverlayView

@MainActor
final class CaptureOverlayView: NSView, CaptureToolbarDelegate {

    enum State {
        case idle
        case draggingNewSelection
        case selected
    }

    private enum DragMode {
        case none
        case creatingSelection
        case movingSelection(startRect: NSRect, mouseOrigin: NSPoint)
        case resizingSelection(handle: ResizeHandle, anchor: NSPoint)
        case drawingAnnotation
    }

    private enum ResizeHandle: CaseIterable {
        case topLeft, topRight, bottomLeft, bottomRight
        case top, bottom, left, right
    }

    var onSelectionStarted: (() -> Void)?
    var onConfirmCopy: ((NSImage, Data) -> Void)?
    var onRequestSave: ((NSImage, Data) -> Void)?
    var onCancel: (() -> Void)?

    private let snapshot: ScreenSnapshot
    private let regionDetector: SmartRegionDetector
    private let toolbar = CaptureToolbarView(frame: .zero)

    private(set) var state: State = .idle
    private(set) var selectionRect: NSRect = .zero
    private var hoveredSmartRect: NSRect? = nil
    private var initialGlobalMousePoint: NSPoint = .zero
    private var hasMovedCursorForSmartDetect = false

    private var dragMode: DragMode = .none
    private var mouseDownPoint: NSPoint = .zero
    private var activeAnnotation: CutloAnnotation? = nil
    private(set) var annotations: [CutloAnnotation] = []
    private var trackingArea: NSTrackingArea?

    private let handleSize: CGFloat = 8.0

    init(frame: NSRect, snapshot: ScreenSnapshot, regionDetector: SmartRegionDetector) {
        self.snapshot = snapshot
        self.regionDetector = regionDetector
        super.init(frame: frame)

        toolbar.delegate = self
        toolbar.isHidden = true
        addSubview(toolbar)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let ta = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeAlways],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(ta)
        trackingArea = ta
    }

    /// Start completely clean and undimmed (ready for direct drag-to-select).
    /// Smart window / UI region highlighting activates only after the user moves the cursor.
    func prepareForPresentation() {
        initialGlobalMousePoint = NSEvent.mouseLocation
        hasMovedCursorForSmartDetect = false
        hoveredSmartRect = nil
        needsDisplay = true
    }

    func refreshHoverRegion() {
        guard state == .idle, hasMovedCursorForSmartDetect else { return }
        let globalMouse = NSEvent.mouseLocation
        hoveredSmartRect = regionDetector.detectRegion(atGlobalPoint: globalMouse, on: snapshot.screen)
        needsDisplay = true
    }

    func resetToIdle() {
        state = .idle
        selectionRect = .zero
        hoveredSmartRect = nil
        initialGlobalMousePoint = NSEvent.mouseLocation
        hasMovedCursorForSmartDetect = false
        annotations.removeAll()
        activeAnnotation = nil
        toolbar.selectTool(nil)
        toolbar.isHidden = true
        NSCursor.crosshair.set()
        needsDisplay = true
    }

    // MARK: - Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }

        // 1. Frozen Retina screen image at 100% natural brightness (no sudden full-screen dark veil!)
        ctx.draw(snapshot.cgImage, in: bounds)

        // 2. Active highlight rect: nil on initial hotkey press so screen stays clean for region drag;
        //    appears only when user moves cursor over a window/sub-region or drags a selection box.
        let highlightRect: NSRect? = {
            switch state {
            case .idle:
                return hoveredSmartRect
            case .draggingNewSelection, .selected:
                return selectionRect.width >= 2 && selectionRect.height >= 2 ? selectionRect : nil
            }
        }()

        if let hr = highlightRect {
            ctx.saveGState()
            let dimAlpha: CGFloat = (state == .idle) ? 0.16 : 0.34
            let path = CGMutablePath()
            path.addRect(bounds)
            path.addRect(hr)
            ctx.addPath(path)
            ctx.setFillColor(NSColor.black.withAlphaComponent(dimAlpha).cgColor)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        }

        // 3. Committed & live annotations clipped strictly to selectionRect
        if let hr = highlightRect, state == .selected {
            ctx.saveGState()
            ctx.clip(to: hr)
            for ann in annotations where ann.tool == .redact {
                ann.draw(in: ctx, isLivePreview: false)
            }
            for ann in annotations where ann.tool != .redact {
                ann.draw(in: ctx, isLivePreview: false)
            }
            if let live = activeAnnotation {
                live.draw(in: ctx, isLivePreview: true)
            }
            ctx.restoreGState()
        }

        // 4. Crisp Sky-Blue Border, 8 Resize Handles, and Minimal W × H Pixel Pill
        if let hr = highlightRect {
            if state == .idle {
                CaptureToolbarView.skyBlue.withAlphaComponent(0.07).setFill()
                hr.fill()
            }
            let border = NSBezierPath(rect: hr.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = state == .idle ? 2.0 : 1.5
            CaptureToolbarView.skyBlue.setStroke()
            border.stroke()

            if state == .selected {
                for (_, hRect) in handleRects(for: hr) {
                    let oval = NSBezierPath(ovalIn: hRect)
                    NSColor.white.setFill()
                    oval.fill()
                    oval.lineWidth = 1.5
                    CaptureToolbarView.skyBlue.setStroke()
                    oval.stroke()
                }
            }

            drawDimensionBadge(for: hr)
        }
    }

    private func drawDimensionBadge(for rect: NSRect) {
        let pxW = max(1, Int(round(rect.width * snapshot.backingScale)))
        let pxH = max(1, Int(round(rect.height * snapshot.backingScale)))
        let text = "\(pxW) × \(pxH)"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11.5, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let tSize = (text as NSString).size(withAttributes: attrs)
        let badgeW = ceil(tSize.width) + 14
        let badgeH: CGFloat = 22

        var bx = rect.minX
        var by = rect.maxY + 6
        if by + badgeH > bounds.maxY - 6 {
            by = rect.maxY - badgeH - 6
            bx = rect.minX + 6
        }
        bx = max(6, min(bx, bounds.maxX - badgeW - 6))
        by = max(6, min(by, bounds.maxY - badgeH - 6))

        let pill = NSRect(x: bx, y: by, width: badgeW, height: badgeH)
        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: pill, xRadius: 5, yRadius: 5).fill()
        (text as NSString).draw(
            at: NSPoint(x: pill.minX + 7, y: round(pill.midY - tSize.height / 2)),
            withAttributes: attrs
        )
    }

    // MARK: - Toolbar Layout

    private func layoutToolbar() {
        guard state == .selected, selectionRect.width >= 4, selectionRect.height >= 4 else {
            toolbar.isHidden = true
            return
        }
        toolbar.isHidden = false
        toolbar.setUndoEnabled(!annotations.isEmpty)

        let tbSize = toolbar.frame.size
        var x = selectionRect.maxX - tbSize.width
        x = max(6, min(x, bounds.maxX - tbSize.width - 6))

        let belowY = selectionRect.minY - tbSize.height - 8
        let aboveY = selectionRect.maxY + 8
        let y: CGFloat
        if belowY >= 6 {
            y = belowY
        } else if aboveY + tbSize.height <= bounds.maxY - 6 {
            y = aboveY
        } else {
            x = max(8, min(selectionRect.maxX - tbSize.width - 8, bounds.maxX - tbSize.width - 8))
            y = max(8, selectionRect.minY + 8)
        }
        toolbar.frame.origin = NSPoint(x: round(x), y: round(y))
    }

    // MARK: - Mouse Handling

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if state == .idle {
            if !hasMovedCursorForSmartDetect {
                let g = NSEvent.mouseLocation
                if hypot(g.x - initialGlobalMousePoint.x, g.y - initialGlobalMousePoint.y) >= 3.0 {
                    hasMovedCursorForSmartDetect = true
                }
            }
            if hasMovedCursorForSmartDetect {
                refreshHoverRegion()
            }
            NSCursor.crosshair.set()
        } else if state == .selected {
            updateCursor(at: pt)
        }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let pt = convert(event.locationInWindow, from: nil)

        if !toolbar.isHidden && toolbar.frame.contains(pt) {
            return
        }

        // Double-click inside selection -> instant copy to clipboard & finish!
        if state == .selected, event.clickCount == 2, selectionRect.contains(pt), toolbar.selectedTool == nil {
            confirmCopyToClipboard()
            return
        }

        mouseDownPoint = pt

        switch state {
        case .idle, .draggingNewSelection:
            onSelectionStarted?()
            dragMode = .creatingSelection
            state = .draggingNewSelection
            selectionRect = NSRect(origin: pt, size: .zero)
            toolbar.isHidden = true
            needsDisplay = true

        case .selected:
            // 1. Resize handles / borders take priority when no drawing tool is armed (or outside inner rect)
            if let handle = hitTestResizeHandle(at: pt) {
                if toolbar.selectedTool == nil || !selectionRect.insetBy(dx: 6, dy: 6).contains(pt) {
                    dragMode = .resizingSelection(handle: handle, anchor: anchorPoint(for: handle, in: selectionRect))
                    return
                }
            }

            // 2. Inside selection
            if selectionRect.contains(pt) {
                if let tool = toolbar.selectedTool {
                    dragMode = .drawingAnnotation
                    var ann = CutloAnnotation(
                        id: UUID(),
                        batchID: nil,
                        tool: tool,
                        shapeStyle: toolbar.shapeStyle,
                        markStyle: toolbar.markStyle,
                        lineStyle: toolbar.lineStyle,
                        redactStyle: toolbar.redactStyle,
                        startPoint: pt,
                        endPoint: pt,
                        points: [pt],
                        color: toolbar.selectedColor,
                        strokeWidth: toolbar.thickness.pointWidth
                    )
                    if tool == .redact && (toolbar.redactStyle == .antiAIMosaic || toolbar.selectedColorIndex == 0) {
                        // Use clean ink black by default for solid redaction and mosaic opaque fallback
                        ann.color = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 1.0)
                    }
                    activeAnnotation = ann
                } else {
                    dragMode = .movingSelection(startRect: selectionRect, mouseOrigin: pt)
                }
                return
            }

            // 3. Dragging outside current selection starts a brand-new selection immediately
            onSelectionStarted?()
            annotations.removeAll()
            activeAnnotation = nil
            toolbar.selectTool(nil)
            toolbar.isHidden = true
            dragMode = .creatingSelection
            state = .draggingNewSelection
            selectionRect = NSRect(origin: pt, size: .zero)
            needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))

        switch dragMode {
        case .none:
            break

        case .creatingSelection:
            selectionRect = normalizedRect(from: mouseDownPoint, to: pt)
            needsDisplay = true

        case .movingSelection(let startRect, let origin):
            var nx = startRect.origin.x + (pt.x - origin.x)
            var ny = startRect.origin.y + (pt.y - origin.y)
            nx = max(0, min(nx, bounds.width - startRect.width))
            ny = max(0, min(ny, bounds.height - startRect.height))
            // Move existing annotations along with the selection if none were drawn yet
            let dx = round(nx) - selectionRect.origin.x
            let dy = round(ny) - selectionRect.origin.y
            selectionRect.origin = NSPoint(x: round(nx), y: round(ny))
            if dx != 0 || dy != 0 {
                for i in annotations.indices {
                    annotations[i].startPoint.x += dx
                    annotations[i].startPoint.y += dy
                    annotations[i].endPoint.x += dx
                    annotations[i].endPoint.y += dy
                    annotations[i].points = annotations[i].points.map { NSPoint(x: $0.x + dx, y: $0.y + dy) }
                }
            }
            layoutToolbar()
            needsDisplay = true

        case .resizingSelection(let handle, let anchor):
            var r = selectionRect
            switch handle {
            case .topLeft, .topRight, .bottomLeft, .bottomRight:
                r = normalizedRect(from: anchor, to: pt)
            case .left, .right:
                let minX = min(anchor.x, pt.x)
                let maxX = max(anchor.x, pt.x)
                r.origin.x = minX
                r.size.width = max(4, maxX - minX)
            case .top, .bottom:
                let minY = min(anchor.y, pt.y)
                let maxY = max(anchor.y, pt.y)
                r.origin.y = minY
                r.size.height = max(4, maxY - minY)
            }
            selectionRect = r.intersection(bounds)
            layoutToolbar()
            needsDisplay = true

        case .drawingAnnotation:
            guard var ann = activeAnnotation else { return }
            let clamped = clampPoint(pt, to: selectionRect)
            ann.endPoint = clamped
            ann.points.append(clamped)
            activeAnnotation = ann
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        let pt = clampToBounds(convert(event.locationInWindow, from: nil))

        switch dragMode {
        case .none:
            break

        case .creatingSelection:
            let draggedDist = hypot(pt.x - mouseDownPoint.x, pt.y - mouseDownPoint.y)
            if draggedDist < 4.0, let smart = hoveredSmartRect, smart.width >= 12, smart.height >= 12 {
                // Single click -> snap directly to smart-detected window or UI sub-region!
                selectionRect = smart
                state = .selected
            } else if selectionRect.width >= 6 && selectionRect.height >= 6 {
                selectionRect = selectionRect.integral.intersection(bounds)
                state = .selected
            } else {
                state = .idle
                selectionRect = .zero
                refreshHoverRegion()
            }
            layoutToolbar()
            needsDisplay = true

        case .movingSelection, .resizingSelection:
            selectionRect = selectionRect.integral.intersection(bounds)
            layoutToolbar()
            needsDisplay = true

        case .drawingAnnotation:
            if var ann = activeAnnotation {
                activeAnnotation = nil
                commitDrawnAnnotation(&ann)
            }
            layoutToolbar()
            needsDisplay = true
        }

        dragMode = .none
    }

    /// Right-click resets the active selection for quick re-selection,
    /// or exits capture when no selection is active. Saving is directly on the toolbar [保存] button.
    override func rightMouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if !toolbar.isHidden && toolbar.frame.contains(pt) { return }

        if state == .selected {
            resetToIdle()
            refreshHoverRegion()
        } else {
            onCancel?()
        }
    }

    // MARK: - Keyboard Handling

    override func keyDown(with event: NSEvent) {
        let code = Int(event.keyCode)
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])

        // Esc -> cancel immediately
        if code == kVK_Escape {
            onCancel?()
            return
        }

        // Return / Numpad Enter -> copy to clipboard and exit!
        if code == kVK_Return || code == kVK_ANSI_KeypadEnter {
            if state == .selected {
                confirmCopyToClipboard()
            }
            return
        }

        // Cmd+C -> copy, Cmd+S -> save, Cmd+Z -> undo
        if flags == .command, let ch = event.charactersIgnoringModifiers?.lowercased() {
            if ch == "c", state == .selected {
                confirmCopyToClipboard()
                return
            }
            if ch == "s", state == .selected {
                requestSaveToDisk()
                return
            }
            if ch == "z", state == .selected {
                performUndo()
                return
            }
        }

        // Quick single-key tool selection while selected
        if state == .selected, flags.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased() {
            switch ch {
            case "1", "r":
                toolbar.selectTool(toolbar.selectedTool == .shape ? nil : .shape)
                layoutToolbar()
            case "2", "a":
                toolbar.selectTool(toolbar.selectedTool == .mark ? nil : .mark)
                layoutToolbar()
            case "3", "l":
                toolbar.selectTool(toolbar.selectedTool == .line ? nil : .line)
                layoutToolbar()
            case "4", "m":
                toolbar.selectTool(toolbar.selectedTool == .redact ? nil : .redact)
                layoutToolbar()
            default:
                break
            }
        }
    }

    // MARK: - Commit, Auto-Redact & Output

    private func commitDrawnAnnotation(_ ann: inout CutloAnnotation) {
        switch ann.tool {
        case .shape:
            guard ann.boundingRect.width >= 3 && ann.boundingRect.height >= 3 else { return }
            annotations.append(ann)

        case .redact:
            let raw = ann.boundingRect
            guard (raw.width >= 3 && raw.height >= 1) || (raw.width >= 1 && raw.height >= 3) else { return }
            // Apply automatic anti-side-channel fringe & asymmetric width padding
            let padded = AntiAIRedactor.expandForSideChannelProtection(
                rect: raw,
                within: selectionRect,
                isAutoDetected: false
            )
            ann.startPoint = NSPoint(x: padded.minX, y: padded.minY)
            ann.endPoint = NSPoint(x: padded.maxX, y: padded.maxY)
            if ann.redactStyle == .antiAIMosaic {
                ann.bakedRedactionImage = AntiAIRedactor.bakeZeroInfoMosaic(
                    rect: padded,
                    sourceCGImage: snapshot.cgImage,
                    sourceViewBounds: bounds,
                    backingScale: snapshot.backingScale
                )
            }
            annotations.append(ann)

        case .mark:
            if ann.markStyle == .arrow {
                guard hypot(ann.endPoint.x - ann.startPoint.x, ann.endPoint.y - ann.startPoint.y) >= 4 else { return }
            } else {
                guard ann.points.count >= 2 else { return }
            }
            annotations.append(ann)

        case .line:
            if ann.lineStyle == .straight {
                guard hypot(ann.endPoint.x - ann.startPoint.x, ann.endPoint.y - ann.startPoint.y) >= 4 else { return }
            } else {
                guard ann.points.count >= 2 else { return }
            }
            annotations.append(ann)
        }
    }

    private func performUndo() {
        guard let last = annotations.last else { return }
        if let batch = last.batchID {
            annotations.removeAll { $0.batchID == batch }
        } else {
            annotations.removeLast()
        }
        toolbar.setUndoEnabled(!annotations.isEmpty)
        needsDisplay = true
    }

    private func renderCurrentOutput() -> (image: NSImage, pngData: Data)? {
        guard state == .selected else { return nil }
        return CutloImageRenderer.renderFlattened(
            fullScreenCGImage: snapshot.cgImage,
            screenBounds: bounds,
            selectionRect: selectionRect,
            backingScale: snapshot.backingScale,
            annotations: annotations
        )
    }

    private func confirmCopyToClipboard() {
        guard let output = renderCurrentOutput() else { return }
        onConfirmCopy?(output.image, output.pngData)
    }

    private func requestSaveToDisk() {
        guard let output = renderCurrentOutput() else { return }
        onRequestSave?(output.image, output.pngData)
    }

    // MARK: - CaptureToolbarDelegate

    func toolbarDidSelectTool(_ tool: CutloTool?) {
        layoutToolbar()
        needsDisplay = true
    }

    func toolbarDidChangeColor(_ color: NSColor) {}
    func toolbarDidChangeThickness(_ thickness: StrokeThickness) {}
    func toolbarDidChangeShapeStyle(_ style: ShapeStyle) {}
    func toolbarDidChangeMarkStyle(_ style: MarkStyle) {}
    func toolbarDidChangeLineStyle(_ style: LineDrawStyle) {}
    func toolbarDidChangeRedactStyle(_ style: RedactStyle) {}

    func toolbarDidClickAutoRedact() {
        guard state == .selected,
              let croppedCG = CutloImageRenderer.cropSelectionCGImage(
                  fullScreenCGImage: snapshot.cgImage,
                  screenBounds: bounds,
                  selectionRect: selectionRect
              ) else { return }

        let targetRect = selectionRect
        let style = toolbar.redactStyle
        let solidColor = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 1.0)
        toolbar.setAutoRedactProgress(scanning: true)
        layoutToolbar()

        AntiAIRedactor.detectSensitiveRects(in: croppedCG, selectionRect: targetRect) { [weak self] rects in
            guard let self else { return }
            let batchID = UUID()
            for r in rects {
                var ann = CutloAnnotation(
                    id: UUID(),
                    batchID: batchID,
                    tool: .redact,
                    redactStyle: style,
                    startPoint: NSPoint(x: r.minX, y: r.minY),
                    endPoint: NSPoint(x: r.maxX, y: r.maxY),
                    color: solidColor,
                    strokeWidth: 0
                )
                if style == .antiAIMosaic {
                    ann.bakedRedactionImage = AntiAIRedactor.bakeZeroInfoMosaic(
                        rect: r,
                        sourceCGImage: self.snapshot.cgImage,
                        sourceViewBounds: self.bounds,
                        backingScale: self.snapshot.backingScale
                    )
                }
                self.annotations.append(ann)
            }
            let status = rects.isEmpty ? "未检出敏感信息" : "✨ 已自动打码 \(rects.count) 处"
            self.toolbar.setAutoRedactProgress(scanning: false, statusText: status)
            self.layoutToolbar()
            self.needsDisplay = true
        }
    }

    func toolbarDidClickUndo() {
        performUndo()
    }

    func toolbarDidClickSave() {
        requestSaveToDisk()
    }

    func toolbarDidClickConfirm() {
        confirmCopyToClipboard()
    }

    // MARK: - Geometry Helpers

    private func normalizedRect(from a: NSPoint, to b: NSPoint) -> NSRect {
        NSRect(
            x: min(a.x, b.x),
            y: min(a.y, b.y),
            width: abs(b.x - a.x),
            height: abs(b.y - a.y)
        )
    }

    private func clampToBounds(_ p: NSPoint) -> NSPoint {
        NSPoint(x: max(0, min(bounds.width, p.x)), y: max(0, min(bounds.height, p.y)))
    }

    private func clampPoint(_ p: NSPoint, to r: NSRect) -> NSPoint {
        NSPoint(x: max(r.minX, min(r.maxX, p.x)), y: max(r.minY, min(r.maxY, p.y)))
    }

    private func handleRects(for r: NSRect) -> [(ResizeHandle, NSRect)] {
        let s = handleSize
        return [
            (.topLeft,     NSRect(x: r.minX - s / 2, y: r.maxY - s / 2, width: s, height: s)),
            (.topRight,    NSRect(x: r.maxX - s / 2, y: r.maxY - s / 2, width: s, height: s)),
            (.bottomLeft,  NSRect(x: r.minX - s / 2, y: r.minY - s / 2, width: s, height: s)),
            (.bottomRight, NSRect(x: r.maxX - s / 2, y: r.minY - s / 2, width: s, height: s)),
            (.top,         NSRect(x: r.midX - s / 2, y: r.maxY - s / 2, width: s, height: s)),
            (.bottom,      NSRect(x: r.midX - s / 2, y: r.minY - s / 2, width: s, height: s)),
            (.left,        NSRect(x: r.minX - s / 2, y: r.midY - s / 2, width: s, height: s)),
            (.right,       NSRect(x: r.maxX - s / 2, y: r.midY - s / 2, width: s, height: s)),
        ]
    }

    private func hitTestResizeHandle(at pt: NSPoint) -> ResizeHandle? {
        guard selectionRect.width >= 4, selectionRect.height >= 4 else { return nil }
        for (handle, hRect) in handleRects(for: selectionRect) {
            if hRect.insetBy(dx: -4, dy: -4).contains(pt) {
                return handle
            }
        }
        let r = selectionRect
        let t: CGFloat = 5
        if NSRect(x: r.minX, y: r.maxY - t, width: r.width, height: t * 2).contains(pt) { return .top }
        if NSRect(x: r.minX, y: r.minY - t, width: r.width, height: t * 2).contains(pt) { return .bottom }
        if NSRect(x: r.minX - t, y: r.minY, width: t * 2, height: r.height).contains(pt) { return .left }
        if NSRect(x: r.maxX - t, y: r.minY, width: t * 2, height: r.height).contains(pt) { return .right }
        return nil
    }

    private func anchorPoint(for handle: ResizeHandle, in r: NSRect) -> NSPoint {
        switch handle {
        case .topLeft:     return NSPoint(x: r.maxX, y: r.minY)
        case .topRight:    return NSPoint(x: r.minX, y: r.minY)
        case .bottomLeft:  return NSPoint(x: r.maxX, y: r.maxY)
        case .bottomRight: return NSPoint(x: r.minX, y: r.maxY)
        case .top:         return NSPoint(x: r.midX, y: r.minY)
        case .bottom:      return NSPoint(x: r.midX, y: r.maxY)
        case .left:        return NSPoint(x: r.maxX, y: r.midY)
        case .right:       return NSPoint(x: r.minX, y: r.midY)
        }
    }

    private func updateCursor(at pt: NSPoint) {
        if !toolbar.isHidden && toolbar.frame.contains(pt) {
            NSCursor.arrow.set()
            return
        }
        if let h = hitTestResizeHandle(at: pt), (toolbar.selectedTool == nil || !selectionRect.insetBy(dx: 6, dy: 6).contains(pt)) {
            switch h {
            case .left, .right: NSCursor.resizeLeftRight.set()
            case .top, .bottom: NSCursor.resizeUpDown.set()
            default: NSCursor.crosshair.set()
            }
            return
        }
        if selectionRect.contains(pt) {
            if toolbar.selectedTool == nil {
                NSCursor.openHand.set()
            } else {
                NSCursor.crosshair.set()
            }
            return
        }
        NSCursor.crosshair.set()
    }
}

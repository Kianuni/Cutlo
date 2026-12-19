import Carbon
import Cocoa

/// Global screenshot shortcut manager using Carbon `RegisterEventHotKey`.
/// Defaults to `F1` (`kVK_F1`, modifiers `0`) and supports bare F1–F20 or any modifier chord.
final class HotkeyManager {

    static let shared = HotkeyManager()

    private static let keyCodeDefaultsKey = "cutlo.hotkey.keyCode"
    private static let modifiersDefaultsKey = "cutlo.hotkey.modifiers"

    private var hotKeyRef: EventHotKeyRef?
    private var eventHandlerRef: EventHandlerRef?
    private var onTrigger: (() -> Void)?
    private var isSuspended = false

    private init() {}

    var currentBinding: (keyCode: UInt32, modifiers: UInt32) {
        if UserDefaults.standard.object(forKey: Self.keyCodeDefaultsKey) == nil {
            return (UInt32(kVK_F1), 0)
        }
        let code = UInt32(UserDefaults.standard.integer(forKey: Self.keyCodeDefaultsKey))
        let mods = UInt32(UserDefaults.standard.integer(forKey: Self.modifiersDefaultsKey))
        if code == 0 && mods == 0 {
            return (UInt32(kVK_F1), 0)
        }
        return (code, mods)
    }

    var displayString: String {
        let (code, mods) = currentBinding
        return Self.formatHotkey(keyCode: code, carbonModifiers: mods)
    }

    func register(onTrigger: @escaping () -> Void) {
        self.onTrigger = onTrigger
        rebind()
    }

    func updateBinding(keyCode: UInt32, carbonModifiers: UInt32) {
        UserDefaults.standard.set(Int(keyCode), forKey: Self.keyCodeDefaultsKey)
        UserDefaults.standard.set(Int(carbonModifiers), forKey: Self.modifiersDefaultsKey)
        rebind()
    }

    func resetToDefaultF1() {
        UserDefaults.standard.removeObject(forKey: Self.keyCodeDefaultsKey)
        UserDefaults.standard.removeObject(forKey: Self.modifiersDefaultsKey)
        rebind()
    }

    func suspend() {
        isSuspended = true
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    func resume() {
        isSuspended = false
        rebind()
    }

    private func rebind() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
        guard !isSuspended else { return }
        installHandlerIfNeeded()

        let (code, mods) = currentBinding
        var ref: EventHotKeyRef?
        let hkID = EventHotKeyID(signature: OSType(0x4354_4C4F), id: 1) // 'CTLO'
        if RegisterEventHotKey(code, mods, hkID, GetApplicationEventTarget(), 0, &ref) == noErr {
            hotKeyRef = ref
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let ptr = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(
            GetEventDispatcherTarget(),
            { _, _, userData -> OSStatus in
                guard let userData else { return OSStatus(eventNotHandledErr) }
                let mgr = Unmanaged<HotkeyManager>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    mgr.onTrigger?()
                }
                return noErr
            },
            1,
            &spec,
            ptr,
            &eventHandlerRef
        )
    }

    // MARK: - Formatting & Validation

    static func isFunctionKey(_ keyCode: UInt32) -> Bool {
        let fKeys: Set<UInt32> = [
            UInt32(kVK_F1), UInt32(kVK_F2), UInt32(kVK_F3), UInt32(kVK_F4),
            UInt32(kVK_F5), UInt32(kVK_F6), UInt32(kVK_F7), UInt32(kVK_F8),
            UInt32(kVK_F9), UInt32(kVK_F10), UInt32(kVK_F11), UInt32(kVK_F12),
            UInt32(kVK_F13), UInt32(kVK_F14), UInt32(kVK_F15), UInt32(kVK_F16),
            UInt32(kVK_F17), UInt32(kVK_F18), UInt32(kVK_F19), UInt32(kVK_F20),
        ]
        return fKeys.contains(keyCode)
    }

    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var c: UInt32 = 0
        if flags.contains(.control) { c |= UInt32(controlKey) }
        if flags.contains(.option)  { c |= UInt32(optionKey) }
        if flags.contains(.shift)   { c |= UInt32(shiftKey) }
        if flags.contains(.command) { c |= UInt32(cmdKey) }
        return c
    }

    static func formatHotkey(keyCode: UInt32, carbonModifiers: UInt32) -> String {
        var prefix = ""
        if carbonModifiers & UInt32(controlKey) != 0 { prefix += "⌃" }
        if carbonModifiers & UInt32(optionKey)  != 0 { prefix += "⌥" }
        if carbonModifiers & UInt32(shiftKey)   != 0 { prefix += "⇧" }
        if carbonModifiers & UInt32(cmdKey)     != 0 { prefix += "⌘" }
        return prefix + keyName(for: keyCode)
    }

    static func keyName(for keyCode: UInt32) -> String {
        let map: [UInt32: String] = [
            UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3", UInt32(kVK_F4): "F4",
            UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6", UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8",
            UInt32(kVK_F9): "F9", UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
            UInt32(kVK_F13): "F13", UInt32(kVK_F14): "F14", UInt32(kVK_F15): "F15", UInt32(kVK_F16): "F16",
            UInt32(kVK_F17): "F17", UInt32(kVK_F18): "F18", UInt32(kVK_F19): "F19", UInt32(kVK_F20): "F20",
            UInt32(kVK_ANSI_A): "A", UInt32(kVK_ANSI_B): "B", UInt32(kVK_ANSI_C): "C", UInt32(kVK_ANSI_D): "D",
            UInt32(kVK_ANSI_E): "E", UInt32(kVK_ANSI_F): "F", UInt32(kVK_ANSI_G): "G", UInt32(kVK_ANSI_H): "H",
            UInt32(kVK_ANSI_I): "I", UInt32(kVK_ANSI_J): "J", UInt32(kVK_ANSI_K): "K", UInt32(kVK_ANSI_L): "L",
            UInt32(kVK_ANSI_M): "M", UInt32(kVK_ANSI_N): "N", UInt32(kVK_ANSI_O): "O", UInt32(kVK_ANSI_P): "P",
            UInt32(kVK_ANSI_Q): "Q", UInt32(kVK_ANSI_R): "R", UInt32(kVK_ANSI_S): "S", UInt32(kVK_ANSI_T): "T",
            UInt32(kVK_ANSI_U): "U", UInt32(kVK_ANSI_V): "V", UInt32(kVK_ANSI_W): "W", UInt32(kVK_ANSI_X): "X",
            UInt32(kVK_ANSI_Y): "Y", UInt32(kVK_ANSI_Z): "Z",
            UInt32(kVK_ANSI_0): "0", UInt32(kVK_ANSI_1): "1", UInt32(kVK_ANSI_2): "2", UInt32(kVK_ANSI_3): "3",
            UInt32(kVK_ANSI_4): "4", UInt32(kVK_ANSI_5): "5", UInt32(kVK_ANSI_6): "6", UInt32(kVK_ANSI_7): "7",
            UInt32(kVK_ANSI_8): "8", UInt32(kVK_ANSI_9): "9",
            UInt32(kVK_Space): "Space",
        ]
        return map[keyCode] ?? "Key\(keyCode)"
    }
}

/// Pixel-exact optically centered keycap display view (uses CoreText glyph path bounds
/// so uppercase/alphanumeric labels like "F1" or "⌘⇧A" sit dead-center vertically).
private final class HotkeyBadgeView: NSView {

    var text: String = "" {
        didSet { needsDisplay = true }
    }

    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let fill = isDark
            ? NSColor.white.withAlphaComponent(0.06)
            : NSColor.black.withAlphaComponent(0.035)

        let boxRect = bounds.insetBy(dx: 0.75, dy: 0.75)
        let bgPath = NSBezierPath(roundedRect: boxRect, xRadius: 9, yRadius: 9)
        fill.setFill()
        bgPath.fill()

        bgPath.lineWidth = 1.5
        CaptureToolbarView.skyBlue.setStroke()
        bgPath.stroke()

        guard !text.isEmpty, let ctx = NSGraphicsContext.current?.cgContext else { return }

        let font = NSFont.monospacedSystemFont(ofSize: 20, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: NSColor.labelColor,
        ]
        let attrStr = NSAttributedString(string: text, attributes: attrs)
        let line = CTLineCreateWithAttributedString(attrStr)
        let glyphBounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)

        let drawX = round(bounds.midX - glyphBounds.midX)
        let drawY = round(bounds.midY - glyphBounds.midY)

        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: drawX, y: drawY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}

/// Single-window global shortcut recorder.
@MainActor
final class HotkeyRecorderWindowController: NSWindowController, NSWindowDelegate {

    var onHotkeyChanged: (() -> Void)?
    private let badgeView = HotkeyBadgeView(frame: .zero)
    private var localMonitor: Any?

    init() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 340, height: 156),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        win.title = "设置截图快捷键"
        win.isReleasedWhenClosed = false
        win.level = .floating
        win.center()
        super.init(window: win)
        win.delegate = self
        setupUI(in: win)
    }

    required init?(coder: NSCoder) { fatalError() }

    private func setupUI(in win: NSWindow) {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 340, height: 156))

        let hint = NSTextField(labelWithString: "请直接按下新的快捷键（如 F1 或 ⌥A / ⌘⇧A）：")
        hint.font = .systemFont(ofSize: 13)
        hint.textColor = .secondaryLabelColor
        hint.frame = NSRect(x: 24, y: 116, width: 292, height: 20)
        root.addSubview(hint)

        badgeView.frame = NSRect(x: 24, y: 58, width: 292, height: 46)
        badgeView.text = HotkeyManager.shared.displayString
        root.addSubview(badgeView)

        let resetBtn = NSButton(title: "恢复默认 (F1)", target: self, action: #selector(resetClicked))
        resetBtn.bezelStyle = .rounded
        resetBtn.frame = NSRect(x: 24, y: 16, width: 120, height: 28)
        root.addSubview(resetBtn)

        let doneBtn = NSButton(title: "完成", target: self, action: #selector(doneClicked))
        doneBtn.bezelStyle = .rounded
        doneBtn.keyEquivalent = "\r"
        doneBtn.bezelColor = CaptureToolbarView.skyBlue
        doneBtn.frame = NSRect(x: 236, y: 16, width: 80, height: 28)
        root.addSubview(doneBtn)

        win.contentView = root
    }

    func present() {
        HotkeyManager.shared.suspend()
        badgeView.text = HotkeyManager.shared.displayString
        installKeyMonitor()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    private func installKeyMonitor() {
        removeKeyMonitor()
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            let code = UInt32(event.keyCode)
            if code == UInt32(kVK_Escape) {
                self.close()
                return nil
            }
            if code == UInt32(kVK_Return) || code == UInt32(kVK_ANSI_KeypadEnter) {
                self.close()
                return nil
            }
            let mods = HotkeyManager.carbonModifiers(from: event.modifierFlags)
            guard mods != 0 || HotkeyManager.isFunctionKey(code) else {
                NSSound.beep()
                return nil
            }
            HotkeyManager.shared.updateBinding(keyCode: code, carbonModifiers: mods)
            self.badgeView.text = HotkeyManager.shared.displayString
            self.onHotkeyChanged?()
            return nil
        }
    }

    private func removeKeyMonitor() {
        if let monitor = localMonitor {
            NSEvent.removeMonitor(monitor)
            localMonitor = nil
        }
    }

    @objc private func resetClicked() {
        HotkeyManager.shared.resetToDefaultF1()
        badgeView.text = HotkeyManager.shared.displayString
        onHotkeyChanged?()
    }

    @objc private func doneClicked() {
        close()
    }

    func windowWillClose(_ notification: Notification) {
        removeKeyMonitor()
        HotkeyManager.shared.resume()
    }
}

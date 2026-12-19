import Cocoa
import ServiceManagement
import UniformTypeIdentifiers

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, CaptureSessionCoordinator {

    private var statusItem: NSStatusItem!
    private var captureMenuItem: NSMenuItem!
    private var launchAtLoginItem: NSMenuItem!

    private var overlayControllers: [CaptureOverlayController] = []
    private var hotkeyWindowController: HotkeyRecorderWindowController?
    private var previousApp: NSRunningApplication?
    private var isCapturing = false
    private var appNapActivity: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // Prevent App Nap latency so global hotkey F1 freezes the screen instantaneously.
        appNapActivity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiatedAllowingIdleSystemSleep],
            reason: "Instant screenshot hotkey responsiveness"
        )

        setupMenuBar()
        HotkeyManager.shared.register { [weak self] in
            Task { @MainActor in
                self?.triggerCapture()
            }
        }
    }

    // MARK: - Minimal 4-Item Menu Bar

    private func setupMenuBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = Self.makeMenuBarIcon()
            button.toolTip = "Cutlo"
        }

        let menu = NSMenu()

        captureMenuItem = NSMenuItem(
            title: "开始截图 (\(HotkeyManager.shared.displayString))",
            action: #selector(captureClicked),
            keyEquivalent: ""
        )
        captureMenuItem.target = self
        menu.addItem(captureMenuItem)

        let shortcutItem = NSMenuItem(
            title: "设置快捷键…",
            action: #selector(openShortcutRecorder),
            keyEquivalent: ","
        )
        shortcutItem.target = self
        menu.addItem(shortcutItem)

        launchAtLoginItem = NSMenuItem(
            title: "开机自动启动",
            action: #selector(toggleLaunchAtLogin),
            keyEquivalent: ""
        )
        launchAtLoginItem.target = self
        launchAtLoginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
        menu.addItem(launchAtLoginItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 Cutlo",
            action: #selector(quitClicked),
            keyEquivalent: "q"
        )
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func refreshCaptureMenuTitle() {
        captureMenuItem?.title = "开始截图 (\(HotkeyManager.shared.displayString))"
    }

    /// Minimal monoline menu bar template icon matching Cutlo's AppIcon:
    /// a single continuous rounded selection frame ('C') with a crisp '+' crosshair at the top-right corner.
    private static func makeMenuBarIcon() -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let img = NSImage(size: size, flipped: false) { _ in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            let span: CGFloat = 13.0
            let stroke: CGFloat = 1.55
            let center = CGPoint(x: 9.0, y: 9.0)

            let offset = span * 0.045
            let half = span * 0.45
            let cx = center.x - offset
            let cy = center.y - offset
            let minX = cx - half, maxX = cx + half
            let minY = cy - half, maxY = cy + half
            let rad = span * 0.21

            let plusArm = span * 0.155
            let gap = stroke * 1.40 + plusArm

            let p = CGMutablePath()
            p.move(to: CGPoint(x: maxX - gap, y: maxY))
            p.addArc(tangent1End: CGPoint(x: minX, y: maxY), tangent2End: CGPoint(x: minX, y: minY), radius: rad)
            p.addArc(tangent1End: CGPoint(x: minX, y: minY), tangent2End: CGPoint(x: maxX, y: minY), radius: rad)
            p.addArc(tangent1End: CGPoint(x: maxX, y: minY), tangent2End: CGPoint(x: maxX, y: maxY), radius: rad)
            p.addLine(to: CGPoint(x: maxX, y: maxY - gap))

            p.move(to: CGPoint(x: maxX - plusArm, y: maxY))
            p.addLine(to: CGPoint(x: maxX + plusArm, y: maxY))
            p.move(to: CGPoint(x: maxX, y: maxY - plusArm))
            p.addLine(to: CGPoint(x: maxX, y: maxY + plusArm))

            ctx.addPath(p)
            ctx.setStrokeColor(NSColor.black.cgColor)
            ctx.setLineWidth(stroke)
            ctx.setLineCap(.round)
            ctx.setLineJoin(.round)
            ctx.strokePath()
            return true
        }
        img.isTemplate = true
        return img
    }

    // MARK: - Menu Actions

    @objc private func captureClicked() {
        // Let the menu close cleanly before freezing the display
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            self?.triggerCapture()
        }
    }

    @objc private func openShortcutRecorder() {
        if hotkeyWindowController == nil {
            let wc = HotkeyRecorderWindowController()
            wc.onHotkeyChanged = { [weak self] in
                self?.refreshCaptureMenuTitle()
            }
            hotkeyWindowController = wc
        }
        hotkeyWindowController?.present()
    }

    @objc private func toggleLaunchAtLogin() {
        do {
            if SMAppService.mainApp.status == .enabled {
                try SMAppService.mainApp.unregister()
            } else {
                try SMAppService.mainApp.register()
            }
        } catch {}
        launchAtLoginItem.state = (SMAppService.mainApp.status == .enabled) ? .on : .off
    }

    @objc private func quitClicked() {
        NSApp.terminate(nil)
    }

    // MARK: - Capture Flow

    func triggerCapture() {
        guard !isCapturing else { return }
        if !overlayControllers.isEmpty {
            return
        }
        isCapturing = true
        previousApp = NSWorkspace.shared.frontmostApplication

        // Snapshot window bounds synchronously BEFORE showing any overlay
        let detector = SmartRegionDetector()

        Task { @MainActor in
            let snapshots = await ScreenCapturer.captureAllScreens()
            self.isCapturing = false

            guard !snapshots.isEmpty else {
                self.promptScreenRecordingPermission()
                return
            }

            var controllers: [CaptureOverlayController] = []
            for snap in snapshots {
                let c = CaptureOverlayController(snapshot: snap, regionDetector: detector)
                c.coordinator = self
                controllers.append(c)
            }
            self.overlayControllers = controllers
            for c in controllers {
                c.present()
            }
        }
    }

    private func promptScreenRecordingPermission() {
        CGRequestScreenCaptureAccess()
        let alert = NSAlert()
        alert.messageText = "需要屏幕录制权限"
        alert.informativeText = "请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」中开启 Cutlo，然后重新按快捷键截图。"
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "取消")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn,
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    private func endSessionAndRestoreFocus() {
        for c in overlayControllers {
            c.tearDown()
        }
        overlayControllers.removeAll()

        let prev = previousApp
        previousApp = nil
        NSApp.setActivationPolicy(.accessory)
        if let prev, !prev.isTerminated, prev.bundleIdentifier != Bundle.main.bundleIdentifier {
            prev.activate()
        }
    }

    // MARK: - CaptureSessionCoordinator

    func overlayDidBeginSelection(_ activeController: CaptureOverlayController) {
        for c in overlayControllers where c !== activeController {
            c.clearSelectionFromSibling()
        }
    }

    func overlayDidCopyAndFinish(image: NSImage, pngData: Data) {
        CutloImageRenderer.copyToClipboard(image: image, pngData: pngData)
        endSessionAndRestoreFocus()
    }

    func overlayDidRequestSave(image: NSImage, pngData: Data, from controller: CaptureOverlayController) {
        // Hide freeze overlays temporarily so the system Save dialog sits unobstructed on desktop
        for c in overlayControllers {
            c.setTemporarilyHidden(true)
        }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.title = "保存截图"
        panel.prompt = "保存"
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        panel.nameFieldStringValue = "Cutlo-\(formatter.string(from: Date())).png"

        NSApp.activate(ignoringOtherApps: true)
        let response = panel.runModal()
        if response == .OK, let url = panel.url {
            do {
                try pngData.write(to: url, options: .atomic)
                endSessionAndRestoreFocus()
            } catch {
                NSAlert(error: error).runModal()
                for c in overlayControllers {
                    c.setTemporarilyHidden(false)
                }
            }
        } else {
            // User cancelled Save dialog -> restore overlay with all annotations preserved!
            for c in overlayControllers {
                c.setTemporarilyHidden(false)
            }
        }
    }

    func overlayDidCancelCapture() {
        endSessionAndRestoreFocus()
    }
}

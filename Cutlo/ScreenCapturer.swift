import ApplicationServices
import Cocoa
import ScreenCaptureKit

struct ScreenSnapshot {
    let screen: NSScreen
    let cgImage: CGImage
    let backingScale: CGFloat
}

/// Captures frozen Retina images of all connected displays and detects windows /
/// fine-grained UI sub-regions beneath the pointer.
enum ScreenCapturer {

    /// Check or prompt Screen Recording permission and capture every active display.
    static func captureAllScreens() async -> [ScreenSnapshot] {
        let screens = await MainActor.run { NSScreen.screens }
        guard !screens.isEmpty else { return [] }

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            let ownBundleID = Bundle.main.bundleIdentifier
            let excludedApps = content.applications.filter { $0.bundleIdentifier == ownBundleID }

            var snapshots: [ScreenSnapshot] = []
            for screen in screens {
                guard let displayID = await MainActor.run(body: {
                    screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
                }),
                let scDisplay = content.displays.first(where: { $0.displayID == displayID }) else {
                    continue
                }

                let scale = await MainActor.run { screen.backingScaleFactor }
                let frame = await MainActor.run { screen.frame }
                let backingRect = await MainActor.run { screen.convertRectToBacking(frame) }
                let mode = CGDisplayCopyDisplayMode(displayID)

                let maxPixelW = max(
                    Int(round(backingRect.width)),
                    mode?.pixelWidth ?? 0,
                    Int(round(frame.width * scale))
                )
                let maxPixelH = max(
                    Int(round(backingRect.height)),
                    mode?.pixelHeight ?? 0,
                    Int(round(frame.height * scale))
                )

                let filter = SCContentFilter(
                    display: scDisplay,
                    excludingApplications: excludedApps,
                    exceptingWindows: []
                )
                let config = SCStreamConfiguration()
                config.width = max(1, maxPixelW)
                config.height = max(1, maxPixelH)
                config.showsCursor = false
                config.colorSpaceName = CGColorSpace.sRGB
                config.captureResolution = .best

                let cgImg = try await SCScreenshotManager.captureImage(
                    contentFilter: filter,
                    configuration: config
                )
                let effectiveScale = max(scale, CGFloat(cgImg.width) / max(1.0, frame.width))
                snapshots.append(ScreenSnapshot(screen: screen, cgImage: cgImg, backingScale: effectiveScale))
            }
            return snapshots
        } catch {
            return []
        }
    }
}

/// Snapshots visible window bounds (in global AppKit bottom-left screen coordinates)
/// and optionally inspects Accessibility UI elements under the cursor for smart region snapping.
final class SmartRegionDetector {

    /// Ordered front-to-back visible window rects in global AppKit screen space.
    private let windowRects: [NSRect]
    private let primaryScreenHeight: CGFloat
    private let ownPID: pid_t

    init() {
        self.ownPID = ProcessInfo.processInfo.processIdentifier
        let primaryFrame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        self.primaryScreenHeight = primaryFrame.height

        let ignoredSystemOwners: Set<String> = [
            "Wallpaper",
            "Dock",
            "Window Server",
            "WindowManager",
        ]

        var rects: [NSRect] = []
        if let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for info in infoList {
                guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                      ownerPID != ownPID else { continue }
                if let ownerName = info[kCGWindowOwnerName as String] as? String,
                   ignoredSystemOwners.contains(ownerName) {
                    continue
                }
                let layer = info[kCGWindowLayer as String] as? Int ?? 0
                // Keep normal application windows (layer 0) and floating utility panels
                guard layer == 0 || layer == 3 else { continue }
                let alpha = info[kCGWindowAlpha as String] as? Double ?? 1.0
                guard alpha > 0.05 else { continue }

                guard let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                      let quartzRect = CGRect(dictionaryRepresentation: boundsDict),
                      quartzRect.width >= 24,
                      quartzRect.height >= 24 else { continue }

                // Convert Quartz top-left global coords -> AppKit bottom-left global coords
                let appKitY = primaryFrame.height - quartzRect.origin.y - quartzRect.height
                let appKitRect = NSRect(
                    x: quartzRect.origin.x,
                    y: appKitY,
                    width: quartzRect.width,
                    height: quartzRect.height
                )
                rects.append(appKitRect)
            }
        }
        self.windowRects = rects
    }

    /// Returns the smart-detected UI sub-region or window rect in `screen`-local coordinates
    /// for a global AppKit mouse position `globalPoint`.
    /// Never returns a full-display backdrop rect so the user is never surprised by a full-screen cover.
    func detectRegion(atGlobalPoint globalPoint: NSPoint, on screen: NSScreen) -> NSRect? {
        let screenFrame = screen.frame
        guard screenFrame.contains(globalPoint) else { return nil }

        func isFullDisplayCover(_ local: NSRect) -> Bool {
            local.width >= screenFrame.width * 0.98 && local.height >= screenFrame.height * 0.94
        }

        // 1. Find topmost window containing globalPoint
        let matchedWindow = windowRects.first { $0.contains(globalPoint) }

        // 2. If Accessibility is trusted, try to snap to a meaningful UI sub-region
        //    (e.g. chat pane, sidebar, card, image, dialog) inside that window.
        if AXIsProcessTrusted(),
           let axRect = queryAccessibilityRegion(atGlobalPoint: globalPoint, withinWindow: matchedWindow) {
            let local = toLocalClamped(globalRect: axRect, screenFrame: screenFrame)
            if local.width >= 20, local.height >= 16, !isFullDisplayCover(local) {
                return local
            }
        }

        // 3. Fall back to the snapped window rect (skipping full-screen desktop backdrops)
        if let winRect = matchedWindow {
            let local = toLocalClamped(globalRect: winRect, screenFrame: screenFrame)
            if local.width >= 20, local.height >= 16, !isFullDisplayCover(local) {
                return local
            }
        }
        return nil
    }

    private func toLocalClamped(globalRect: NSRect, screenFrame: NSRect) -> NSRect {
        let clipped = globalRect.intersection(screenFrame)
        guard !clipped.isNull else { return .zero }
        return NSRect(
            x: round(clipped.minX - screenFrame.minX),
            y: round(clipped.minY - screenFrame.minY),
            width: round(clipped.width),
            height: round(clipped.height)
        )
    }

    private func queryAccessibilityRegion(atGlobalPoint globalPoint: NSPoint, withinWindow windowRect: NSRect?) -> NSRect? {
        let quartzX = Float(globalPoint.x)
        let quartzY = Float(primaryScreenHeight - globalPoint.y)

        let systemWide = AXUIElementCreateSystemWide()
        var elementRef: AXUIElement?
        let err = AXUIElementCopyElementAtPosition(systemWide, quartzX, quartzY, &elementRef)
        guard err == .success, var current = elementRef else { return nil }

        var pid: pid_t = 0
        AXUIElementGetPid(current, &pid)
        guard pid != ownPID else { return nil }

        // Walk up at most 4 levels if the leaf element is a tiny glyph/icon (< 28x20 pt)
        for _ in 0..<5 {
            if let qRect = axQuartzFrame(of: current) {
                let appKitY = primaryScreenHeight - qRect.origin.y - qRect.height
                let candidate = NSRect(x: qRect.origin.x, y: appKitY, width: qRect.width, height: qRect.height)

                if candidate.width >= 32, candidate.height >= 22 {
                    if let win = windowRect {
                        let clipped = candidate.intersection(win)
                        if !clipped.isNull, clipped.width >= 28, clipped.height >= 20 {
                            return clipped
                        }
                    } else {
                        return candidate
                    }
                }
            }
            var parentRef: CFTypeRef?
            if AXUIElementCopyAttributeValue(current, kAXParentAttribute as CFString, &parentRef) == .success,
               let parent = parentRef {
                current = (parent as! AXUIElement)
            } else {
                break
            }
        }
        return nil
    }

    private func axQuartzFrame(of element: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef, let sVal = sizeRef,
              CFGetTypeID(pVal) == AXValueGetTypeID(),
              CFGetTypeID(sVal) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        guard AXValueGetValue(pVal as! AXValue, .cgPoint, &pt),
              AXValueGetValue(sVal as! AXValue, .cgSize, &sz),
              sz.width.isFinite, sz.height.isFinite, sz.width > 1, sz.height > 1 else {
            return nil
        }
        return CGRect(origin: pt, size: sz)
    }
}

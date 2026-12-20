import Cocoa
import UniformTypeIdentifiers

/// Core annotation and redaction tools:
/// 1. 圈选 (Shape: Rectangle / Ellipse)
/// 2. 标记 (Mark: Arrow / Highlighter)
/// 3. 划线 (Line: Straight Line / Freehand Pen)
/// 4. 打码 (Redact: Anti-AI Zero-Info Mosaic / 100% Solid Block)
enum CutloTool: Int, CaseIterable {
    case shape = 0
    case mark = 1
    case line = 2
    case redact = 3

    var title: String {
        switch self {
        case .shape: return "圈选"
        case .mark: return "标记"
        case .line: return "划线"
        case .redact: return "打码"
        }
    }

    var sfSymbol: String {
        switch self {
        case .shape: return "rectangle.on.rectangle.circle"
        case .mark: return "arrow.up.right"
        case .line: return "pencil.line"
        case .redact: return "checkerboard.rectangle"
        }
    }
}

enum ShapeStyle: Int {
    case rectangle = 0
    case ellipse = 1
}

enum MarkStyle: Int {
    case arrow = 0
    case highlighter = 1
}

enum LineDrawStyle: Int {
    case straight = 0
    case freehand = 1
}

enum RedactStyle: Int {
    case antiAIMosaic = 0
    case solidBlock = 1
}

enum StrokeThickness: Int, CaseIterable {
    case thin = 0
    case medium = 1
    case bold = 2

    var pointWidth: CGFloat {
        switch self {
        case .thin: return 2.2
        case .medium: return 4.0
        case .bold: return 6.5
        }
    }

    var title: String {
        switch self {
        case .thin: return "细"
        case .medium: return "中"
        case .bold: return "粗"
        }
    }
}

/// A single committed or in-progress annotation on the screenshot canvas.
struct CutloAnnotation {
    let id: UUID
    var batchID: UUID?
    let tool: CutloTool
    var shapeStyle: ShapeStyle = .rectangle
    var markStyle: MarkStyle = .arrow
    var lineStyle: LineDrawStyle = .straight
    var redactStyle: RedactStyle = .antiAIMosaic

    var startPoint: NSPoint
    var endPoint: NSPoint
    var points: [NSPoint] = []
    var color: NSColor
    var strokeWidth: CGFloat
    var bakedRedactionImage: CGImage? = nil

    var boundingRect: NSRect {
        let minX = min(startPoint.x, endPoint.x)
        let minY = min(startPoint.y, endPoint.y)
        let maxX = max(startPoint.x, endPoint.x)
        let maxY = max(startPoint.y, endPoint.y)
        return NSRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Draw annotation into `ctx` (bottom-left AppKit/CG coordinate space, scaled by 1.0 in points).
    func draw(in ctx: CGContext, isLivePreview: Bool = false) {
        ctx.saveGState()
        defer { ctx.restoreGState() }

        switch tool {
        case .shape:
            let r = boundingRect
            guard r.width > 1, r.height > 1 else { return }
            ctx.setStrokeColor(color.withAlphaComponent(1.0).cgColor)
            ctx.setLineWidth(strokeWidth)
            ctx.setLineJoin(.round)
            if shapeStyle == .rectangle {
                let path = CGPath(roundedRect: r, cornerWidth: 3, cornerHeight: 3, transform: nil)
                ctx.addPath(path)
                ctx.strokePath()
            } else {
                ctx.strokeEllipse(in: r)
            }

        case .mark:
            if markStyle == .arrow {
                drawArrow(in: ctx)
            } else {
                drawPolyline(in: ctx, width: strokeWidth * 4.2, alpha: 0.36)
            }

        case .line:
            if lineStyle == .straight {
                let len = hypot(endPoint.x - startPoint.x, endPoint.y - startPoint.y)
                guard len > 1 else { return }
                ctx.setStrokeColor(color.withAlphaComponent(1.0).cgColor)
                ctx.setLineWidth(strokeWidth)
                ctx.setLineCap(.round)
                ctx.move(to: startPoint)
                ctx.addLine(to: endPoint)
                ctx.strokePath()
            } else {
                drawPolyline(in: ctx, width: strokeWidth, alpha: 1.0)
            }

        case .redact:
            let r = boundingRect
            guard r.width > 0, r.height > 0 else { return }
            if redactStyle == .solidBlock {
                // Outward-align to integral device pixels on final/committed draw so fractional edges never anti-alias
                let targetRect = isLivePreview ? r : Self.pixelOutwardAlignedRect(r, in: ctx)
                ctx.setShouldAntialias(false)
                // Force 100% full opacity so underlying pixels cannot be recovered.
                ctx.setFillColor(color.withAlphaComponent(1.0).cgColor)
                ctx.fill(targetRect)
            } else if isLivePreview && bakedRedactionImage == nil {
                ctx.setFillColor(NSColor.black.withAlphaComponent(0.32).cgColor)
                ctx.fill(r)
                ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.75).cgColor)
                ctx.setLineWidth(1.2)
                ctx.setLineDash(phase: 0, lengths: [4, 4])
                ctx.stroke(r)
            } else {
                let targetRect = isLivePreview ? r : Self.pixelOutwardAlignedRect(r, in: ctx)
                ctx.setShouldAntialias(false)
                // Always paint a 100% opaque base fill across the entire redaction rect first,
                // guaranteeing zero underlying pixel bleed-through for narrow strips, fractional edges,
                // or whenever a baked mosaic image is missing or unusable.
                ctx.setFillColor(color.withAlphaComponent(1.0).cgColor)
                ctx.fill(targetRect)
                if let cg = Self.usableOpaqueRedactionImage(bakedRedactionImage) {
                    ctx.interpolationQuality = .none
                    ctx.draw(cg, in: targetRect)
                }
            }
        }
    }

    private static func pixelOutwardAlignedRect(_ rect: NSRect, in ctx: CGContext) -> CGRect {
        let dev = ctx.convertToDeviceSpace(rect).standardized
        guard dev.width > 0, dev.height > 0 else { return rect }
        let minX = floor(dev.minX)
        let minY = floor(dev.minY)
        let alignedDev = CGRect(
            x: minX,
            y: minY,
            width: max(1.0, ceil(dev.maxX) - minX),
            height: max(1.0, ceil(dev.maxY) - minY)
        )
        return ctx.convertToUserSpace(alignedDev).standardized
    }

    /// Verifies that a baked redaction bitmap has non-zero dimensions and 100% opaque pixels.
    private static func usableOpaqueRedactionImage(_ cgImage: CGImage?) -> CGImage? {
        guard let cgImage, cgImage.width > 0, cgImage.height > 0 else { return nil }
        switch cgImage.alphaInfo {
        case .none, .noneSkipLast, .noneSkipFirst:
            return cgImage
        default:
            break
        }
        let w = cgImage.width
        let h = cgImage.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        guard let cs = CGColorSpace(name: CGColorSpace.sRGB),
              let checkCtx = CGContext(
                  data: &buf,
                  width: w,
                  height: h,
                  bitsPerComponent: 8,
                  bytesPerRow: w * 4,
                  space: cs,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              ) else {
            return nil
        }
        checkCtx.interpolationQuality = .none
        checkCtx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        for idx in stride(from: 3, to: buf.count, by: 4) where buf[idx] < 255 {
            return nil
        }
        return cgImage
    }

    private func drawPolyline(in ctx: CGContext, width: CGFloat, alpha: CGFloat) {
        guard !points.isEmpty else { return }
        ctx.setAlpha(alpha)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        defer {
            ctx.endTransparencyLayer()
            ctx.setAlpha(1.0)
        }
        let opaque = color.withAlphaComponent(1.0).cgColor
        if points.count == 1 {
            let p = points[0]
            ctx.setFillColor(opaque)
            ctx.fillEllipse(in: CGRect(x: p.x - width / 2, y: p.y - width / 2, width: width, height: width))
            return
        }
        ctx.setStrokeColor(opaque)
        ctx.setLineWidth(width)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: points[0])
        for i in 1..<points.count {
            ctx.addLine(to: points[i])
        }
        ctx.strokePath()
    }

    private func drawArrow(in ctx: CGContext) {
        let dx = endPoint.x - startPoint.x
        let dy = endPoint.y - startPoint.y
        let totalLen = hypot(dx, dy)
        guard totalLen > 3 else { return }

        let angle = atan2(dy, dx)
        let headLen = min(max(14.0, strokeWidth * 4.4), totalLen * 0.48)
        let wingAngle: CGFloat = .pi / 6.2

        let leftWing = CGPoint(
            x: endPoint.x - headLen * cos(angle - wingAngle),
            y: endPoint.y - headLen * sin(angle - wingAngle)
        )
        let rightWing = CGPoint(
            x: endPoint.x - headLen * cos(angle + wingAngle),
            y: endPoint.y - headLen * sin(angle + wingAngle)
        )
        let neck = CGPoint(
            x: endPoint.x - headLen * 0.72 * cos(angle),
            y: endPoint.y - headLen * 0.72 * sin(angle)
        )

        let opaque = color.withAlphaComponent(1.0).cgColor
        ctx.setStrokeColor(opaque)
        ctx.setFillColor(opaque)
        ctx.setLineWidth(strokeWidth)
        ctx.setLineCap(.round)

        ctx.move(to: startPoint)
        ctx.addLine(to: neck)
        ctx.strokePath()

        ctx.move(to: endPoint)
        ctx.addLine(to: leftWing)
        ctx.addLine(to: neck)
        ctx.addLine(to: rightWing)
        ctx.closePath()
        ctx.fillPath()
    }
}

/// Flattens the selected region and all committed annotations into a single-layer
/// Retina bitmap (zero editable vector layers, zero hidden pixel residue).
enum CutloImageRenderer {

    /// Crops `fullScreenCGImage` to `selectionRect` (in `screenBounds` bottom-left point coords).
    static func cropSelectionCGImage(
        fullScreenCGImage: CGImage,
        screenBounds: NSRect,
        selectionRect: NSRect
    ) -> CGImage? {
        guard screenBounds.width > 1, screenBounds.height > 1 else { return nil }
        let clamped = selectionRect.intersection(NSRect(origin: .zero, size: screenBounds.size))
        guard clamped.width >= 2, clamped.height >= 2 else { return nil }

        let scaleX = CGFloat(fullScreenCGImage.width) / screenBounds.width
        let scaleY = CGFloat(fullScreenCGImage.height) / screenBounds.height

        let pxX = max(0, round(clamped.minX * scaleX))
        let pxW = max(1, min(CGFloat(fullScreenCGImage.width) - pxX, round(clamped.width * scaleX)))
        let pxH = max(1, round(clamped.height * scaleY))
        // CGImage.cropping uses top-left pixel origin
        let pxYTop = max(0, min(CGFloat(fullScreenCGImage.height) - pxH, CGFloat(fullScreenCGImage.height) - round(clamped.maxY * scaleY)))

        return fullScreenCGImage.cropping(to: CGRect(x: pxX, y: pxYTop, width: pxW, height: pxH))
    }

    /// Renders a flattened, lossless maximum-resolution PNG + NSImage of `selectionRect`
    /// with `annotations` baked in (1:1 pixel crop from `fullScreenCGImage` with zero resampling blur).
    static func renderFlattened(
        fullScreenCGImage: CGImage,
        screenBounds: NSRect,
        selectionRect: NSRect,
        backingScale: CGFloat,
        annotations: [CutloAnnotation]
    ) -> (image: NSImage, pngData: Data)? {
        let clamped = selectionRect.intersection(NSRect(origin: .zero, size: screenBounds.size))
        guard clamped.width >= 2, clamped.height >= 2 else { return nil }

        let croppedBase = cropSelectionCGImage(
            fullScreenCGImage: fullScreenCGImage,
            screenBounds: screenBounds,
            selectionRect: clamped
        )
        let nativeScaleX = CGFloat(fullScreenCGImage.width) / max(1.0, screenBounds.width)
        let nativeScaleY = CGFloat(fullScreenCGImage.height) / max(1.0, screenBounds.height)
        let scaleX = max(1.0, backingScale, nativeScaleX)
        let scaleY = max(1.0, backingScale, nativeScaleY)

        let outW = croppedBase?.width ?? max(2, Int(round(clamped.width * scaleX)))
        let outH = croppedBase?.height ?? max(2, Int(round(clamped.height * scaleY)))
        guard outW >= 2, outH >= 2 else { return nil }

        let cs = fullScreenCGImage.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!

        guard let ctx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // 1. Draw 1:1 native-resolution base screenshot pixels with zero interpolation blur
        if let croppedBase, croppedBase.width == outW, croppedBase.height == outH {
            ctx.interpolationQuality = .none
            ctx.draw(croppedBase, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        } else {
            ctx.saveGState()
            ctx.interpolationQuality = .high
            ctx.scaleBy(x: CGFloat(outW) / clamped.width, y: CGFloat(outH) / clamped.height)
            ctx.translateBy(x: -clamped.minX, y: -clamped.minY)
            ctx.draw(fullScreenCGImage, in: CGRect(origin: .zero, size: screenBounds.size))
            ctx.restoreGState()
        }

        // 2. Transform into overlay point coordinates to draw crisp Retina vector annotations & redactions
        ctx.interpolationQuality = .high
        ctx.scaleBy(x: CGFloat(outW) / clamped.width, y: CGFloat(outH) / clamped.height)
        ctx.translateBy(x: -clamped.minX, y: -clamped.minY)

        // Bake redactions FIRST so subsequent arrows/boxes sit cleanly on top of redactions
        for ann in annotations where ann.tool == .redact {
            ann.draw(in: ctx, isLivePreview: false)
        }
        for ann in annotations where ann.tool != .redact {
            ann.draw(in: ctx, isLivePreview: false)
        }

        guard let finalCG = ctx.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: finalCG)
        rep.size = clamped.size
        guard let pngData = rep.representation(using: .png, properties: [:]) else { return nil }

        let nsImage = NSImage(size: clamped.size)
        nsImage.addRepresentation(rep)
        return (nsImage, pngData)
    }

    static func copyToClipboard(image: NSImage, pngData: Data) {
        let pb = NSPasteboard.general
        pb.clearContents()
        let item = NSPasteboardItem()
        item.setData(pngData, forType: .png)
        if let tiff = image.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        pb.writeObjects([item])
    }
}

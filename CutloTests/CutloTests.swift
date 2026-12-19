import Cocoa
import XCTest

final class CutloTests: XCTestCase {

    // MARK: - 1. Physical Zero-Information CSPRNG Mosaic

    func testZeroInfoMosaicEliminatesInteriorChromaticityAndUsesCSPRNG() throws {
        let viewBounds = NSRect(x: 0, y: 0, width: 200, height: 120)
        let scale: CGFloat = 2.0
        let pxW = Int(viewBounds.width * scale)
        let pxH = Int(viewBounds.height * scale)

        let secretRect = NSRect(x: 60, y: 40, width: 80, height: 40)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: pxW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))

        // Neutral light-gray exterior (240, 240, 240)
        ctx.setFillColor(CGColor(srgbRed: 240.0 / 255.0, green: 240.0 / 255.0, blue: 240.0 / 255.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))

        // High-chroma neon magenta interior that would bleed into any traditional blur/pixelate filter
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.0, blue: 1.0, alpha: 1.0))
        ctx.fill(secretRect.insetBy(dx: 1, dy: 1))

        let sourceCG = try XCTUnwrap(ctx.makeImage())

        let mosaicA = try XCTUnwrap(AntiAIRedactor.bakeZeroInfoMosaic(
            rect: secretRect,
            sourceCGImage: sourceCG,
            sourceViewBounds: viewBounds,
            backingScale: scale
        ))
        let mosaicB = try XCTUnwrap(AntiAIRedactor.bakeZeroInfoMosaic(
            rect: secretRect,
            sourceCGImage: sourceCG,
            sourceViewBounds: viewBounds,
            backingScale: scale
        ))

        XCTAssertEqual(mosaicA.width, 160)
        XCTAssertEqual(mosaicA.height, 80)

        let bytesA = try extractRGBABytes(from: mosaicA)
        let bytesB = try extractRGBABytes(from: mosaicB)

        // Every pixel must have zero magenta chroma (R == G == B) and 100% opacity (A == 255)
        for idx in stride(from: 0, to: bytesA.count, by: 4) {
            let r = bytesA[idx]
            let g = bytesA[idx + 1]
            let b = bytesA[idx + 2]
            let a = bytesA[idx + 3]
            XCTAssertEqual(r, g, "Neon interior leaked into R/G channel at byte \(idx)")
            XCTAssertEqual(g, b, "Neon interior leaked into G/B channel at byte \(idx)")
            XCTAssertEqual(a, 255, "Mosaic tile must be 100% opaque")
        }

        // Two CSPRNG runs on identical input must not produce identical pixel buffers
        XCTAssertNotEqual(bytesA, bytesB, "CSPRNG mosaic tiles must vary across invocations")
    }

    // MARK: - 2. Anti-Side-Channel Padding

    func testSideChannelPaddingExpandsAsymmetricallyAndClamps() {
        let selection = NSRect(x: 100, y: 100, width: 400, height: 200)
        let tokenRect = NSRect(x: 180, y: 160, width: 90, height: 18)

        var observedWidths = Set<CGFloat>()
        for _ in 0..<12 {
            let padded = AntiAIRedactor.expandForSideChannelProtection(
                rect: tokenRect,
                within: selection,
                isAutoDetected: true
            )
            XCTAssertLessThan(padded.minX, tokenRect.minX)
            XCTAssertGreaterThan(padded.maxX, tokenRect.maxX)
            XCTAssertLessThan(padded.minY, tokenRect.minY)
            XCTAssertGreaterThan(padded.maxY, tokenRect.maxY)
            XCTAssertTrue(selection.contains(padded))
            observedWidths.insert(padded.width)
        }
        XCTAssertGreaterThan(observedWidths.count, 1, "Horizontal padding should randomize token pixel width")
    }

    // MARK: - 3. Maximum Native Resolution & 100% Opaque Solid Redaction

    func testRenderFlattenedPreservesFullNativeMaximumPixelResolutionAndOpaqueSolidBlock() throws {
        // Logical screen: 300 x 200 pt; Native backing buffer: 600 x 400 px (@2x Retina)
        let screenBounds = NSRect(x: 0, y: 0, width: 300, height: 200)
        let pxW = 600
        let pxH = 400
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let baseCtx = try XCTUnwrap(CGContext(
            data: nil,
            width: pxW,
            height: pxH,
            bitsPerComponent: 8,
            bytesPerRow: pxW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        // Bright green background
        baseCtx.setFillColor(CGColor(srgbRed: 0.0, green: 1.0, blue: 0.0, alpha: 1.0))
        baseCtx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        let screenCG = try XCTUnwrap(baseCtx.makeImage())

        let selection = NSRect(x: 50, y: 40, width: 120, height: 80)

        // Pass a deliberately translucent color (alpha 0.2) to .solidBlock; renderer MUST force alpha = 1.0
        let solidAnn = CutloAnnotation(
            id: UUID(),
            batchID: nil,
            tool: .redact,
            redactStyle: .solidBlock,
            startPoint: NSPoint(x: 60, y: 50),
            endPoint: NSPoint(x: 140, y: 100),
            color: NSColor(srgbRed: 0.10, green: 0.10, blue: 0.12, alpha: 0.20),
            strokeWidth: 0
        )

        // Even if caller passes backingScale = 1.0, renderFlattened must preserve full 2x native pixels (240 x 160 px)
        let rendered = try XCTUnwrap(CutloImageRenderer.renderFlattened(
            fullScreenCGImage: screenCG,
            screenBounds: screenBounds,
            selectionRect: selection,
            backingScale: 1.0,
            annotations: [solidAnn]
        ))

        let decodedRep = try XCTUnwrap(NSBitmapImageRep(data: rendered.pngData))
        XCTAssertEqual(decodedRep.pixelsWide, 240, "Saved PNG must default to maximum native pixel width")
        XCTAssertEqual(decodedRep.pixelsHigh, 160, "Saved PNG must default to maximum native pixel height")

        // Center of solid redaction block must have zero green bleed-through from underlying screen
        let centerColor = try XCTUnwrap(decodedRep.colorAt(x: 100, y: 80)?.usingColorSpace(.sRGB))
        XCTAssertLessThan(centerColor.greenComponent, 0.15, "Solid block redaction leaked underlying green pixels")
        XCTAssertEqual(centerColor.alphaComponent, 1.0, accuracy: 0.001)
    }

    // MARK: - 4. On-Device Sensitive Text Pattern Detection

    func testSensitiveRangesDetectsChineseAndDeveloperSecrets() {
        // Construct synthetic API tokens via concatenation so static secret scanners are never tripped
        let fakeOpenAIKey = "sk-" + "proj-" + String(repeating: "Ab9xK2", count: 5)
        let fakeGitHubKey = "ghp_" + String(repeating: "7mQp9Z", count: 5)
        let fakeGoogleKey = "AIza" + String(repeating: "SyB4kL9m", count: 4)

        let sample = """
        联系人手机：13812345678，备用 +86 139-8765-4321
        身份证：11010519900307881X
        邮箱：alice.dev@cutlo.example.com，服务器 192.168.31.42
        验证码：839201，登录密码: Secr3t#99
        OpenAI=\(fakeOpenAIKey) GH=\(fakeGitHubKey) GCP=\(fakeGoogleKey)
        """

        let ranges = AntiAIRedactor.sensitiveRanges(in: sample)
        let matchedStrings = ranges.map { String(sample[$0]) }

        XCTAssertTrue(matchedStrings.contains("13812345678"))
        XCTAssertTrue(matchedStrings.contains("+86 139-8765-4321"))
        XCTAssertTrue(matchedStrings.contains("11010519900307881X"))
        XCTAssertTrue(matchedStrings.contains("alice.dev@cutlo.example.com"))
        XCTAssertTrue(matchedStrings.contains("192.168.31.42"))
        XCTAssertTrue(matchedStrings.contains("839201"))
        XCTAssertTrue(matchedStrings.contains("Secr3t#99"))
        XCTAssertTrue(matchedStrings.contains(fakeOpenAIKey))
        XCTAssertTrue(matchedStrings.contains(fakeGitHubKey))
        XCTAssertTrue(matchedStrings.contains(fakeGoogleKey))

        // Benign plain text must not trigger false positives
        let benign = "今天下午三点讨论产品界面排版，共 4 个按钮。"
        XCTAssertTrue(AntiAIRedactor.sensitiveRanges(in: benign).isEmpty)
    }

    // MARK: - Helpers

    private func extractRGBABytes(from cgImage: CGImage) throws -> [UInt8] {
        let w = cgImage.width
        let h = cgImage.height
        var buf = [UInt8](repeating: 0, count: w * h * 4)
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = try XCTUnwrap(CGContext(
            data: &buf,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
        return buf
    }
}

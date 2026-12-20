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

    // MARK: - 5. Subpixel Fractional Boundary, Pure-White Contrast & Screen-Edge Hygiene

    func testFractionalSubpixelBoundaryHasZeroInteriorLeakageAndPureWhiteContrast() throws {
        let viewBounds = NSRect(x: 0, y: 0, width: 200, height: 120)
        let scale: CGFloat = 2.0
        let pxW = Int(viewBounds.width * scale)
        let pxH = Int(viewBounds.height * scale)

        // Fractional coordinates typical of normalized Apple Vision OCR boxes
        let fractionalSecretRect = NSRect(x: 60.35, y: 40.25, width: 80.40, height: 39.60)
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

        // Pure white (255, 255, 255) exterior
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))

        // Fill right up to the exact fractional boundary with saturated neon cyan-magenta
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.0, blue: 0.85, alpha: 1.0))
        ctx.fill(fractionalSecretRect)

        let sourceCG = try XCTUnwrap(ctx.makeImage())
        let mosaic = try XCTUnwrap(AntiAIRedactor.bakeZeroInfoMosaic(
            rect: fractionalSecretRect,
            sourceCGImage: sourceCG,
            sourceViewBounds: viewBounds,
            backingScale: scale
        ))

        let bytes = try extractRGBABytes(from: mosaic)
        for idx in stride(from: 0, to: bytes.count, by: 4) {
            let r = bytes[idx]
            let g = bytes[idx + 1]
            let b = bytes[idx + 2]
            let a = bytes[idx + 3]
            XCTAssertEqual(r, g, "Fractional OCR boundary leaked interior chroma at byte \(idx)")
            XCTAssertEqual(g, b, "Fractional OCR boundary leaked interior chroma at byte \(idx)")
            XCTAssertLessThan(r, 255, "Every tile on pure white must maintain visible contrast (< 255)")
            XCTAssertEqual(a, 255)
        }
    }

    func testScreenEdgeAndCornerRedactionExcludesOutOfBoundsBlackCanvas() throws {
        let viewBounds = NSRect(x: 0, y: 0, width: 180, height: 120)
        let scale: CGFloat = 2.0
        let pxW = Int(viewBounds.width * scale)
        let pxH = Int(viewBounds.height * scale)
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

        // Pure white screen (e.g. menu bar / top-left document corner)
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))

        // Flush against top-left screen corner (minX == 0, maxY == 120)
        let cornerRect = NSRect(x: 0, y: 90, width: 70, height: 30)
        ctx.scaleBy(x: scale, y: scale)
        ctx.setFillColor(CGColor(srgbRed: 1.0, green: 0.0, blue: 0.0, alpha: 1.0))
        ctx.fill(cornerRect)

        let sourceCG = try XCTUnwrap(ctx.makeImage())
        let mosaic = try XCTUnwrap(AntiAIRedactor.bakeZeroInfoMosaic(
            rect: cornerRect,
            sourceCGImage: sourceCG,
            sourceViewBounds: viewBounds,
            backingScale: scale
        ))

        let bytes = try extractRGBABytes(from: mosaic)
        for idx in stride(from: 0, to: bytes.count, by: 4) {
            let r = bytes[idx]
            let g = bytes[idx + 1]
            let b = bytes[idx + 2]
            XCTAssertEqual(r, g)
            XCTAssertEqual(g, b)
            XCTAssertGreaterThanOrEqual(r, 150, "Out-of-bounds black canvas bled into corner redaction (\(r))")
            XCTAssertLessThan(r, 255)
        }
    }

    // MARK: - 6. Narrow Strips & Missing/Unusable Bake Opaque Fallback

    func testNarrowStripsAndMissingOrTranslucentBakeExportFullyOpaque() throws {
        let screenBounds = NSRect(x: 0, y: 0, width: 220, height: 180)
        let scale: CGFloat = 2.0
        let pxW = Int(screenBounds.width * scale)
        let pxH = Int(screenBounds.height * scale)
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
        // Pure neon green (0, 255, 0) background so any unredacted or translucent pixel is unmistakable
        baseCtx.setFillColor(CGColor(srgbRed: 0.0, green: 1.0, blue: 0.0, alpha: 1.0))
        baseCtx.fill(CGRect(x: 0, y: 0, width: pxW, height: pxH))
        let screenCG = try XCTUnwrap(baseCtx.makeImage())

        let selection = NSRect(x: 10, y: 10, width: 200, height: 160)
        let fallbackInk = NSColor(srgbRed: 0.08, green: 0.08, blue: 0.10, alpha: 0.18) // deliberately low alpha

        // 1) 1.5pt tall horizontal strip (<= old 2pt guard!)
        let hStripRect = NSRect(x: 20, y: 25, width: 140, height: 1.5)
        let hStripBake = AntiAIRedactor.bakeZeroInfoMosaic(
            rect: hStripRect,
            sourceCGImage: screenCG,
            sourceViewBounds: screenBounds,
            backingScale: scale
        )
        XCTAssertNotNil(hStripBake, "1.5pt horizontal strip must still produce a valid baked mosaic")
        let hStripAnn = CutloAnnotation(
            id: UUID(),
            batchID: nil,
            tool: .redact,
            redactStyle: .antiAIMosaic,
            startPoint: hStripRect.origin,
            endPoint: NSPoint(x: hStripRect.maxX, y: hStripRect.maxY),
            color: fallbackInk,
            strokeWidth: 0,
            bakedRedactionImage: hStripBake
        )

        // 2) 1.5pt wide vertical strip (<= old 2pt guard!)
        let vStripRect = NSRect(x: 175, y: 25, width: 1.5, height: 120)
        let vStripBake = AntiAIRedactor.bakeZeroInfoMosaic(
            rect: vStripRect,
            sourceCGImage: screenCG,
            sourceViewBounds: screenBounds,
            backingScale: scale
        )
        XCTAssertNotNil(vStripBake, "1.5pt vertical strip must still produce a valid baked mosaic")
        let vStripAnn = CutloAnnotation(
            id: UUID(),
            batchID: nil,
            tool: .redact,
            redactStyle: .antiAIMosaic,
            startPoint: vStripRect.origin,
            endPoint: NSPoint(x: vStripRect.maxX, y: vStripRect.maxY),
            color: fallbackInk,
            strokeWidth: 0,
            bakedRedactionImage: vStripBake
        )

        // 3) Missing-bake mosaic annotation (bakedRedactionImage == nil)
        let missingBakeRect = NSRect(x: 25, y: 55, width: 90, height: 35)
        let missingBakeAnn = CutloAnnotation(
            id: UUID(),
            batchID: nil,
            tool: .redact,
            redactStyle: .antiAIMosaic,
            startPoint: missingBakeRect.origin,
            endPoint: NSPoint(x: missingBakeRect.maxX, y: missingBakeRect.maxY),
            color: fallbackInk,
            strokeWidth: 0,
            bakedRedactionImage: nil
        )

        // 4) Unusable translucent baked image (alpha < 255) — must be rejected in favor of opaque fallback
        let badCtx = try XCTUnwrap(CGContext(
            data: nil,
            width: 16,
            height: 16,
            bitsPerComponent: 8,
            bytesPerRow: 64,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        badCtx.setFillColor(CGColor(srgbRed: 0.2, green: 0.2, blue: 0.2, alpha: 0.3))
        badCtx.fill(CGRect(x: 0, y: 0, width: 16, height: 16))
        let translucentBake = try XCTUnwrap(badCtx.makeImage())

        let badBakeRect = NSRect(x: 25, y: 105, width: 90, height: 35)
        let badBakeAnn = CutloAnnotation(
            id: UUID(),
            batchID: nil,
            tool: .redact,
            redactStyle: .antiAIMosaic,
            startPoint: badBakeRect.origin,
            endPoint: NSPoint(x: badBakeRect.maxX, y: badBakeRect.maxY),
            color: fallbackInk,
            strokeWidth: 0,
            bakedRedactionImage: translucentBake
        )

        let rendered = try XCTUnwrap(CutloImageRenderer.renderFlattened(
            fullScreenCGImage: screenCG,
            screenBounds: screenBounds,
            selectionRect: selection,
            backingScale: scale,
            annotations: [hStripAnn, vStripAnn, missingBakeAnn, badBakeAnn]
        ))

        let decodedRep = try XCTUnwrap(NSBitmapImageRep(data: rendered.pngData))
        let decodedCG = try XCTUnwrap(decodedRep.cgImage)
        let outBytes = try extractRGBABytes(from: decodedCG)
        let outW = decodedCG.width
        let outH = decodedCG.height

        func assertNoUnderlyingPureGreen(in rectInScreen: NSRect, label: String) {
            let localMinX = Int(floor((rectInScreen.minX - selection.minX) * scale))
            let localMaxX = Int(ceil((rectInScreen.maxX - selection.minX) * scale))
            let localMinYBottom = Int(floor((rectInScreen.minY - selection.minY) * scale))
            let localMaxYBottom = Int(ceil((rectInScreen.maxY - selection.minY) * scale))

            for by in localMinYBottom..<localMaxYBottom {
                let memY = (outH - 1) - by
                for bx in localMinX..<localMaxX {
                    let idx = (memY * outW + bx) * 4
                    let r = outBytes[idx]
                    let g = outBytes[idx + 1]
                    let b = outBytes[idx + 2]
                    let a = outBytes[idx + 3]
                    XCTAssertEqual(a, 255, "\(label) pixel (\(bx),\(by)) was not 100% opaque")
                    let isUnredactedNeonGreen = (r == 0 && g == 255 && b == 0)
                    XCTAssertFalse(isUnredactedNeonGreen, "\(label) left underlying pixel unredacted at (\(bx),\(by))")
                }
            }
            // For missing/bad bake fallback, green channel must strictly match opaque fallbackInk (~20/255), zero bleed!
            if label.contains("fallback") {
                let midX = (localMinX + localMaxX) / 2
                let midYBottom = (localMinYBottom + localMaxYBottom) / 2
                let memY = (outH - 1) - midYBottom
                let idx = (memY * outW + midX) * 4
                XCTAssertLessThan(outBytes[idx + 1], 35, "\(label) leaked green through translucent fallback")
            }
        }

        assertNoUnderlyingPureGreen(in: hStripRect, label: "1.5pt horizontal strip")
        assertNoUnderlyingPureGreen(in: vStripRect, label: "1.5pt vertical strip")
        assertNoUnderlyingPureGreen(in: missingBakeRect, label: "missing-bake fallback")
        assertNoUnderlyingPureGreen(in: badBakeRect, label: "translucent-bake fallback")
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

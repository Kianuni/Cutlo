import Cocoa
import Security
import Vision

/// Physical zero-information redaction and on-device offline sensitive-data detection.
///
/// Security guarantees against multimodal AI and deconvolutional reconstruction:
/// 1. `I(X_interior; Y_output) == 0`: All pixels inside the redaction rectangle are
///    zero-wiped in memory BEFORE exterior border pixels are sampled for background
///    color matching. Tile shades come strictly from `SecRandomCopyBytes`.
/// 2. Side-channel mitigation: Vertical padding swallows anti-aliased glyph fringes,
///    and asymmetric CSPRNG horizontal padding obscures character-count pixel widths.
enum AntiAIRedactor {

    // MARK: - Kernel CSPRNG

    static func randomBytes(count: Int) -> [UInt8] {
        guard count > 0 else { return [] }
        var buffer = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &buffer) != errSecSuccess {
            var rng = SystemRandomNumberGenerator()
            for i in 0..<count {
                buffer[i] = UInt8.random(in: 0...255, using: &rng)
            }
        }
        return buffer
    }

    static func randomCGFloat(in range: ClosedRange<CGFloat>) -> CGFloat {
        let b = randomBytes(count: 4)
        let u = UInt32(b[0]) | (UInt32(b[1]) << 8) | (UInt32(b[2]) << 16) | (UInt32(b[3]) << 24)
        let unit = CGFloat(u) / CGFloat(UInt32.max)
        return range.lowerBound + unit * (range.upperBound - range.lowerBound)
    }

    // MARK: - Anti-Side-Channel Box Expansion

    static func expandForSideChannelProtection(
        rect: NSRect,
        within clampBounds: NSRect,
        isAutoDetected: Bool
    ) -> NSRect {
        guard rect.width > 0, rect.height > 0 else { return rect }

        let vPad: CGFloat = isAutoDetected
            ? max(4.0, min(7.0, rect.height * 0.28))
            : max(3.0, min(5.0, rect.height * 0.16))
        let leftPad: CGFloat = isAutoDetected
            ? randomCGFloat(in: 7.0...18.0)
            : randomCGFloat(in: 4.0...12.0)
        let rightPad: CGFloat = isAutoDetected
            ? randomCGFloat(in: 9.0...22.0)
            : randomCGFloat(in: 5.0...14.0)

        var expanded = NSRect(
            x: floor(rect.minX - leftPad),
            y: floor(rect.minY - vPad),
            width: ceil(rect.width + leftPad + rightPad),
            height: ceil(rect.height + vPad * 2.0)
        )

        if clampBounds.width > 4, clampBounds.height > 4 {
            let clamped = expanded.intersection(clampBounds)
            if clamped.width >= min(rect.width, clampBounds.width),
               clamped.height >= min(rect.height, clampBounds.height) {
                expanded = clamped
            }
        }
        return expanded
    }

    // MARK: - Zero-Information CSPRNG Mosaic

    private struct RGB {
        var r: CGFloat
        var g: CGFloat
        var b: CGFloat
    }

    /// Generates an irreversible mosaic `CGImage` for `rect` (in `sourceViewBounds` bottom-left coords).
    static func bakeZeroInfoMosaic(
        rect: NSRect,
        sourceCGImage: CGImage?,
        sourceViewBounds: NSRect,
        backingScale: CGFloat = 2.0,
        blockPointSize: CGFloat = 7.0
    ) -> CGImage? {
        guard rect.width > 0, rect.height > 0 else { return nil }

        let scale = max(1.0, backingScale)
        let outW = max(1, Int(round(rect.width * scale)))
        let outH = max(1, Int(round(rect.height * scale)))
        let blockPx = max(4, Int(round(blockPointSize * scale)))
        let neutralFallback = RGB(r: 0.92, g: 0.92, b: 0.92)

        var leftColors = [RGB?](repeating: nil, count: outH)
        var rightColors = [RGB?](repeating: nil, count: outH)
        var topColors = [RGB?](repeating: nil, count: outW)
        var bottomColors = [RGB?](repeating: nil, count: outW)

        if let srcCG = sourceCGImage, sourceViewBounds.width > 1, sourceViewBounds.height > 1 {
            let samplePad: CGFloat = 4.0
            let sampleRect = rect.insetBy(dx: -samplePad, dy: -samplePad)
            let padPx = max(2, Int(round(samplePad * scale)))
            let bmpW = max(outW + padPx * 2, Int(round(sampleRect.width * scale)))
            let bmpH = max(outH + padPx * 2, Int(round(sampleRect.height * scale)))
            let cs = CGColorSpace(name: CGColorSpace.sRGB)!
            let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue

            if let sampleCtx = CGContext(
                data: nil,
                width: bmpW,
                height: bmpH,
                bitsPerComponent: 8,
                bytesPerRow: bmpW * 4,
                space: cs,
                bitmapInfo: bitmapInfo
            ), let rawPtr = sampleCtx.data {
                let scaleX = CGFloat(bmpW) / sampleRect.width
                let scaleY = CGFloat(bmpH) / sampleRect.height
                let drawRect = CGRect(
                    x: -(sampleRect.minX - sourceViewBounds.minX) * scaleX,
                    y: -(sampleRect.minY - sourceViewBounds.minY) * scaleY,
                    width: sourceViewBounds.width * scaleX,
                    height: sourceViewBounds.height * scaleY
                )
                // Nearest-neighbor without antialiasing prevents subpixel resampling from smearing
                // interior glyph edge pixels across fractional OCR box boundaries.
                sampleCtx.setShouldAntialias(false)
                sampleCtx.interpolationQuality = .none
                sampleCtx.draw(srcCG, in: drawRect)

                let buf = rawPtr.bindMemory(to: UInt8.self, capacity: bmpW * bmpH * 4)
                let projMinX = (rect.minX - sampleRect.minX) * scaleX
                let projMaxX = (rect.maxX - sampleRect.minX) * scaleX
                let projMinY = (rect.minY - sampleRect.minY) * scaleY
                let projMaxY = (rect.maxY - sampleRect.minY) * scaleY

                // Expand the physical zero-wipe by a 1-pixel guard ring on all 4 sides.
                let wipeMinX = max(0, Int(floor(projMinX)) - 1)
                let wipeMaxX = min(bmpW, Int(ceil(projMaxX)) + 1)
                let wipeMinYBottomUp = max(0, Int(floor(projMinY)) - 1)
                let wipeMaxYBottomUp = min(bmpH, Int(ceil(projMaxY)) + 1)

                // HARD WIPE: physically zero every interior (+ 1px guard ring) byte before reading exterior colors.
                let memTopStart = max(0, bmpH - wipeMaxYBottomUp)
                let memTopEnd = min(bmpH, bmpH - wipeMinYBottomUp)
                if memTopStart < memTopEnd && wipeMinX < wipeMaxX {
                    for memY in memTopStart..<memTopEnd {
                        for x in wipeMinX..<wipeMaxX {
                            let idx = (memY * bmpW + x) * 4
                            buf[idx] = 0
                            buf[idx + 1] = 0
                            buf[idx + 2] = 0
                            buf[idx + 3] = 0
                        }
                    }
                }

                // Restrict sampling strictly to valid in-bounds screen pixels outside the wiped interior
                // so screen-edge / corner redactions never sample zero-initialized black canvas bytes.
                let validMinX = max(0, Int(ceil(drawRect.minX)))
                let validMaxX = min(bmpW, Int(floor(drawRect.maxX)))
                let validMinY = max(0, Int(ceil(drawRect.minY)))
                let validMaxY = min(bmpH, Int(floor(drawRect.maxY)))

                func sampleExteriorValid(_ ax: Int, _ ayBottomUp: Int) -> RGB? {
                    guard ax >= validMinX, ax < validMaxX,
                          ayBottomUp >= validMinY, ayBottomUp < validMaxY else {
                        return nil
                    }
                    if ax >= wipeMinX && ax < wipeMaxX && ayBottomUp >= wipeMinYBottomUp && ayBottomUp < wipeMaxYBottomUp {
                        return nil
                    }
                    let memY = (bmpH - 1) - ayBottomUp
                    let idx = (memY * bmpW + ax) * 4
                    let alpha = buf[idx + 3]
                    guard alpha > 0 else { return nil }
                    let invA = 1.0 / CGFloat(alpha)
                    return RGB(
                        r: min(1.0, CGFloat(buf[idx]) * invA),
                        g: min(1.0, CGFloat(buf[idx + 1]) * invA),
                        b: min(1.0, CGFloat(buf[idx + 2]) * invA)
                    )
                }

                let maxRing = 3
                for row in 0..<outH {
                    let rowT = (CGFloat(row) + 0.5) / CGFloat(outH)
                    let sy = max(0, min(bmpH - 1, Int(floor(projMinY + rowT * (projMaxY - projMinY)))))
                    var lr: CGFloat = 0, lg: CGFloat = 0, lb: CGFloat = 0, lCount = 0
                    var rr: CGFloat = 0, rg: CGFloat = 0, rb: CGFloat = 0, rCount = 0
                    for d in 1...maxRing {
                        if let l = sampleExteriorValid(wipeMinX - d, sy) {
                            lr += l.r; lg += l.g; lb += l.b; lCount += 1
                        }
                        if let r = sampleExteriorValid(wipeMaxX - 1 + d, sy) {
                            rr += r.r; rg += r.g; rb += r.b; rCount += 1
                        }
                    }
                    if lCount > 0 {
                        let inv = 1.0 / CGFloat(lCount)
                        leftColors[row] = RGB(r: lr * inv, g: lg * inv, b: lb * inv)
                    }
                    if rCount > 0 {
                        let inv = 1.0 / CGFloat(rCount)
                        rightColors[row] = RGB(r: rr * inv, g: rg * inv, b: rb * inv)
                    }
                }

                for col in 0..<outW {
                    let colT = (CGFloat(col) + 0.5) / CGFloat(outW)
                    let sx = max(0, min(bmpW - 1, Int(floor(projMinX + colT * (projMaxX - projMinX)))))
                    var tr: CGFloat = 0, tg: CGFloat = 0, tb: CGFloat = 0, tCount = 0
                    var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, bCount = 0
                    for d in 1...maxRing {
                        if let t = sampleExteriorValid(sx, wipeMaxYBottomUp - 1 + d) {
                            tr += t.r; tg += t.g; tb += t.b; tCount += 1
                        }
                        if let b = sampleExteriorValid(sx, wipeMinYBottomUp - d) {
                            br += b.r; bg += b.g; bb += b.b; bCount += 1
                        }
                    }
                    if tCount > 0 {
                        let inv = 1.0 / CGFloat(tCount)
                        topColors[col] = RGB(r: tr * inv, g: tg * inv, b: tb * inv)
                    }
                    if bCount > 0 {
                        let inv = 1.0 / CGFloat(bCount)
                        bottomColors[col] = RGB(r: br * inv, g: bg * inv, b: bb * inv)
                    }
                }
            }
        }

        let cols = (outW + blockPx - 1) / blockPx
        let rows = (outH + blockPx - 1) / blockPx
        let entropy = randomBytes(count: max(1, cols * rows) * 3)

        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let outCtx = CGContext(
            data: nil,
            width: outW,
            height: outH,
            bitsPerComponent: 8,
            bytesPerRow: outW * 4,
            space: cs,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ), let outData = outCtx.data else { return nil }
        let outPtr = outData.bindMemory(to: UInt8.self, capacity: outW * outH * 4)

        for ty in 0..<rows {
            let pyStart = ty * blockPx
            let pyEnd = min(outH, pyStart + blockPx)
            let sampleRow = min(outH - 1, (pyStart + pyEnd) / 2)
            let bottomUpRow = (outH - 1) - sampleRow
            let yFrac = CGFloat(bottomUpRow) / max(1, CGFloat(outH - 1))
            let lc = leftColors[bottomUpRow]
            let rc = rightColors[bottomUpRow]

            for tx in 0..<cols {
                let pxStart = tx * blockPx
                let pxEnd = min(outW, pxStart + blockPx)
                let sampleCol = min(outW - 1, (pxStart + pxEnd) / 2)
                let xFrac = CGFloat(sampleCol) / max(1, CGFloat(outW - 1))
                let tc = topColors[sampleCol]
                let bc = bottomColors[sampleCol]

                let hColor: RGB?
                switch (lc, rc) {
                case let (l?, r?):
                    hColor = RGB(r: l.r + (r.r - l.r) * xFrac, g: l.g + (r.g - l.g) * xFrac, b: l.b + (r.b - l.b) * xFrac)
                case let (l?, nil):
                    hColor = l
                case let (nil, r?):
                    hColor = r
                case (nil, nil):
                    hColor = nil
                }

                let vColor: RGB?
                switch (bc, tc) {
                case let (b?, t?):
                    vColor = RGB(r: b.r + (t.r - b.r) * yFrac, g: b.g + (t.g - b.g) * yFrac, b: b.b + (t.b - b.b) * yFrac)
                case let (b?, nil):
                    vColor = b
                case let (nil, t?):
                    vColor = t
                case (nil, nil):
                    vColor = nil
                }

                let base: RGB
                switch (hColor, vColor) {
                case let (h?, v?):
                    base = RGB(r: (h.r + v.r) * 0.5, g: (h.g + v.g) * 0.5, b: (h.b + v.b) * 0.5)
                case let (h?, nil):
                    base = h
                case let (nil, v?):
                    base = v
                case (nil, nil):
                    base = neutralFallback
                }

                let lum = 0.2126 * base.r + 0.7152 * base.g + 0.0722 * base.b
                let eIdx = (ty * cols + tx) * 3
                let uRole = CGFloat(entropy[eIdx]) / 255.0
                let uMag = CGFloat(entropy[eIdx + 1]) / 255.0
                let uJitter = (CGFloat(entropy[eIdx + 2]) / 255.0 - 0.5) * 0.04

                let direction: CGFloat = lum >= 0.48 ? -1.0 : 1.0
                let delta: CGFloat = (uRole < 0.28)
                    ? direction * (0.025 + uMag * 0.060)
                    : direction * (0.09 + uMag * 0.30)

                let r8 = UInt8(max(0, min(255, round((base.r + delta + uJitter) * 255.0))))
                let g8 = UInt8(max(0, min(255, round((base.g + delta + uJitter) * 255.0))))
                let b8 = UInt8(max(0, min(255, round((base.b + delta + uJitter) * 255.0))))

                for py in pyStart..<pyEnd {
                    let rowBase = py * outW
                    for px in pxStart..<pxEnd {
                        let off = (rowBase + px) * 4
                        outPtr[off] = r8
                        outPtr[off + 1] = g8
                        outPtr[off + 2] = b8
                        outPtr[off + 3] = 255
                    }
                }
            }
        }
        return outCtx.makeImage()
    }

    // MARK: - On-Device Sensitive Text Detection (Regex + Context + Apple Vision)

    /// Regex rules returning the sensitive substring range to redact.
    /// Group 1 (when present) captures ONLY the value after a label (e.g. "密码：123456" -> "123456").
    private static let patterns: [(regex: NSRegularExpression, captureGroup: Int)] = {
        let specs: [(String, Int)] = [
            // Mainland China 11-digit mobile numbers (+86 optional)
            (#"(?<!\d)(?:\+?86[-.\s]?)?1[3-9]\d[-.\s]?\d{4}[-.\s]?\d{4}(?!\d)"#, 0),
            // International / US phone numbers
            (#"(?<!\d)(?:\+?1[-.\s]?)?(?:\(\d{3}\)|\d{3})[-.\s]\d{3}[-.\s]\d{4}(?!\d)"#, 0),
            // Chinese 18-digit Resident ID card
            (#"(?<!\d)[1-9]\d{5}(?:19|20)\d{2}(?:0[1-9]|1[0-2])(?:0[1-9]|[12]\d|3[01])\d{3}[\dXx](?![0-9A-Za-z])"#, 0),
            // US SSN
            (#"\b\d{3}[-\s]\d{2}[-\s]\d{4}\b"#, 0),
            // Bank / credit card numbers (13-19 digits contiguous or 3-5 groups of 4-6 digits)
            (#"(?<!\d)\d{4}[-\s]?\d{4}[-\s]?\d{4}[-\s]?\d{1,7}(?!\d)"#, 0),
            (#"(?<!\d)\d{4}[-\s]\d{6}[-\s]\d{5}(?!\d)"#, 0),
            // Email addresses
            (#"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, 0),
            // IPv4 addresses
            (#"\b(?:(?:25[0-5]|2[0-4]\d|1?\d?\d)\.){3}(?:25[0-5]|2[0-4]\d|1?\d?\d)\b"#, 0),
            // Standalone AI / GitHub / AWS / Cloud API keys & Bearer tokens
            (#"\b(?:sk-(?:live_|test_|proj-|ant-)?[A-Za-z0-9_\-]{20,}|sk_(?:live|test)_[A-Za-z0-9]{16,}|gh[pousr]_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{24,}|AIza[0-9A-Za-z\-_]{30,}|AKIA[0-9A-Z]{16}|xox[baprs]-[A-Za-z0-9\-]{16,})\b"#, 0),
            (#"Bearer\s+([A-Za-z0-9\-._~+/]+=*)"#, 1),
            (#"\b[0-9a-fA-F]{32,}\b"#, 0),
            // Key-value / Chinese & English labeled sensitive fields (captures the value in group 1)
            (#"(?:密码|口令|验证码|校验码|动态码|授权码|密钥|私钥|微信号|身份证号?|银行卡号?|卡号|账号|密码是|验证码是|password|passwd|secret|token|api[_-]?key|access[_-]?key|private[_-]?key|cvv|cvc)\s*[:：=\s]\s*([^\s,，。；;、]{2,})"#, 1),
        ]
        return specs.compactMap { pattern, group in
            guard let rx = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                return nil
            }
            return (rx, group)
        }
    }()

    /// Pure function returning non-overlapping sensitive substring ranges in `text`.
    static func sensitiveRanges(in text: String) -> [Range<String.Index>] {
        let nsLen = (text as NSString).length
        guard nsLen > 0 else { return [] }
        let fullRange = NSRange(location: 0, length: nsLen)
        var nsRanges: [NSRange] = []

        for (rx, group) in patterns {
            for match in rx.matches(in: text, options: [], range: fullRange) {
                let targetIdx = (group < match.numberOfRanges) ? group : 0
                let r = match.range(at: targetIdx)
                guard r.location != NSNotFound, r.length > 0 else { continue }
                nsRanges.append(r)
            }
        }

        // Deduplicate & merge overlapping ranges so we emit one clean redaction box per token.
        nsRanges.sort {
            if $0.location != $1.location { return $0.location < $1.location }
            return $0.length > $1.length
        }
        var merged: [NSRange] = []
        for r in nsRanges {
            if let last = merged.last, r.location <= NSMaxRange(last) {
                let end = max(NSMaxRange(last), NSMaxRange(r))
                merged[merged.count - 1] = NSRange(location: last.location, length: end - last.location)
            } else {
                merged.append(r)
            }
        }
        return merged.compactMap { Range($0, in: text) }
    }

    /// Runs on-device Apple Vision OCR on `selectionCGImage` and returns expanded
    /// anti-side-channel redaction rects in overlay view coordinates (`selectionRect` space).
    static func detectSensitiveRects(
        in selectionCGImage: CGImage,
        selectionRect: NSRect,
        completion: @escaping ([NSRect]) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hans", "zh-Hant", "en-US"]

            let handler = VNImageRequestHandler(cgImage: selectionCGImage, options: [:])
            try? handler.perform([request])

            let observations = request.results ?? []
            var rects: [NSRect] = []

            for obs in observations {
                guard let candidate = obs.topCandidates(1).first else { continue }
                let text = candidate.string
                let matches = sensitiveRanges(in: text)
                guard !matches.isEmpty else { continue }

                for range in matches {
                    let normBox = (try? candidate.boundingBox(for: range))?.boundingBox ?? obs.boundingBox
                    let rawRect = NSRect(
                        x: selectionRect.minX + normBox.minX * selectionRect.width,
                        y: selectionRect.minY + normBox.minY * selectionRect.height,
                        width: normBox.width * selectionRect.width,
                        height: normBox.height * selectionRect.height
                    )
                    let padded = expandForSideChannelProtection(
                        rect: rawRect,
                        within: selectionRect,
                        isAutoDetected: true
                    )
                    rects.append(padded)
                }
            }

            DispatchQueue.main.async {
                completion(rects)
            }
        }
    }
}

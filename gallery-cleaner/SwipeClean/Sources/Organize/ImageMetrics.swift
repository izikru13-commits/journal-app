import CoreGraphics
import Foundation

/// A perceptual fingerprint for finding duplicates: 512 bits of brightness gradients
/// (16×16 horizontal + 16×16 vertical) plus the image's mean color.
/// Resized / re-compressed copies stay within a few bits; different photos don't.
struct ImageFingerprint: Codable, Equatable {
    static let wordCount = 8

    var words: [UInt64]
    var red: UInt8
    var green: UInt8
    var blue: UInt8

    init(words: [UInt64], red: UInt8, green: UInt8, blue: UInt8) {
        self.words = words
        self.red = red
        self.green = green
        self.blue = blue
    }

    func bitDistance(to other: ImageFingerprint) -> Int {
        var d = 0
        for i in 0..<min(words.count, other.words.count) {
            d += (words[i] ^ other.words[i]).nonzeroBitCount
        }
        return d
    }

    /// Largest difference of the mean color across channels (0–255).
    func colorDistance(to other: ImageFingerprint) -> Int {
        max(abs(Int(red) - Int(other.red)), abs(Int(green) - Int(other.green)), abs(Int(blue) - Int(other.blue)))
    }

    func isDuplicate(of other: ImageFingerprint) -> Bool {
        colorDistance(to: other) <= ImageMetrics.duplicateMaxColor
            && bitDistance(to: other) <= ImageMetrics.duplicateMaxBits
    }

    /// Coarse color cell used to find candidates quickly (neighbors are within ±1 per channel).
    var colorCell: [Int] { [Int(red) / 16, Int(green) / 16, Int(blue) / 16] }

    // Stored as a hex string: JSON numbers can't safely hold full 64-bit values everywhere.
    private enum CodingKeys: String, CodingKey { case bits, color }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let hex = try c.decode(String.self, forKey: .bits)
        var parsed: [UInt64] = []
        var index = hex.startIndex
        while index < hex.endIndex {
            let end = hex.index(index, offsetBy: 16, limitedBy: hex.endIndex) ?? hex.endIndex
            guard let word = UInt64(hex[index..<end], radix: 16) else {
                throw DecodingError.dataCorruptedError(forKey: .bits, in: c, debugDescription: "bad fingerprint")
            }
            parsed.append(word)
            index = end
        }
        let color = try c.decode([Int].self, forKey: .color)
        guard color.count == 3 else {
            throw DecodingError.dataCorruptedError(forKey: .color, in: c, debugDescription: "bad color")
        }
        words = parsed
        red = UInt8(clamping: color[0])
        green = UInt8(clamping: color[1])
        blue = UInt8(clamping: color[2])
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        let hex = words.map { word -> String in
            let s = String(word, radix: 16)
            return String(repeating: "0", count: 16 - s.count) + s
        }.joined()
        try c.encode(hex, forKey: .bits)
        try c.encode([Int(red), Int(green), Int(blue)], forKey: .color)
    }
}

/// Pure image measurements used by smart organize (no Vision, no network).
enum ImageMetrics {
    static let duplicateMaxBits = 24
    static let duplicateMaxColor = 12
    /// Below this edge-strength-to-contrast ratio a photo counts as blurry. Sharp photos measure
    /// about 1.0 and up; a clearly out-of-focus one about 0.2–0.5.
    static let blurThreshold = 0.6
    /// Flat, low-contrast frames (sky, a wall) have no edges at all but aren't "blurry".
    static let minContrastForBlur = 12.0

    static func isBlurry(sharpness: Double, contrast: Double) -> Bool {
        contrast >= minContrastForBlur && sharpness < blurThreshold
    }

    /// Renders the image as 8-bit grayscale at the given size.
    static func grayPixels(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard width > 0, height > 0 else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width,
                                      space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return ok ? pixels : nil
    }

    static func meanColor(_ image: CGImage) -> (UInt8, UInt8, UInt8)? {
        let side = 16
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let ok = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let ctx = CGContext(data: buffer.baseAddress, width: side, height: side,
                                      bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard ok else { return nil }
        var r = 0, g = 0, b = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            r += Int(pixels[i])
            g += Int(pixels[i + 1])
            b += Int(pixels[i + 2])
        }
        let n = side * side
        return (UInt8(r / n), UInt8(g / n), UInt8(b / n))
    }

    static func fingerprint(_ image: CGImage) -> ImageFingerprint? {
        let n = 16
        let s = 4
        guard let horizontal = grayPixels(image, width: (n + 1) * s, height: n * s),
              let vertical = grayPixels(image, width: n * s, height: (n + 1) * s),
              let color = meanColor(image) else { return nil }

        // Sum each s×s block into one cell.
        func cells(_ px: [UInt8], cols: Int, rows: Int) -> [Int] {
            var out = [Int](repeating: 0, count: cols * rows)
            let width = cols * s
            for y in 0..<(rows * s) {
                for x in 0..<width {
                    out[(y / s) * cols + x / s] += Int(px[y * width + x])
                }
            }
            return out
        }

        let h = cells(horizontal, cols: n + 1, rows: n)
        let v = cells(vertical, cols: n, rows: n + 1)
        var words = [UInt64](repeating: 0, count: ImageFingerprint.wordCount)
        var bit = 0
        for r in 0..<n {
            for c in 0..<n {
                if h[r * (n + 1) + c] > h[r * (n + 1) + c + 1] { words[bit / 64] |= UInt64(1) << UInt64(bit % 64) }
                bit += 1
            }
        }
        for r in 0..<n {
            for c in 0..<n {
                if v[r * n + c] > v[(r + 1) * n + c] { words[bit / 64] |= UInt64(1) << UInt64(bit % 64) }
                bit += 1
            }
        }
        return ImageFingerprint(words: words, red: color.0, green: color.1, blue: color.2)
    }

    /// Sharpness = mean of the 24 strongest neighbor-pixel differences, divided by the image's contrast.
    /// Works for photos and for flat graphics alike: a sharp edge anywhere keeps the score high,
    /// while blur softens every edge. Measured on a ≤256 px grayscale copy (which also averages out noise).
    static func sharpness(_ image: CGImage, maxSide: Int = 256) -> (sharpness: Double, contrast: Double)? {
        let w0 = image.width
        let h0 = image.height
        guard w0 > 0, h0 > 0 else { return nil }
        let scale = min(1.0, Double(maxSide) / Double(max(w0, h0)))
        let w = max(3, Int((Double(w0) * scale).rounded()))
        let h = max(3, Int((Double(h0) * scale).rounded()))
        guard let px = grayPixels(image, width: w, height: h) else { return nil }

        var sum = 0.0
        var sumSq = 0.0
        var histogram = [Int](repeating: 0, count: 256)
        px.withUnsafeBufferPointer { p in
            for y in 0..<h {
                for x in 0..<w {
                    let i = y * w + x
                    let value = Int(p[i])
                    sum += Double(value)
                    sumSq += Double(value * value)
                    if x + 1 < w { histogram[abs(value - Int(p[i + 1]))] += 1 }
                    if y + 1 < h { histogram[abs(value - Int(p[i + w]))] += 1 }
                }
            }
        }
        let count = Double(w * h)
        let mean = sum / count
        let contrast = (max(0, sumSq / count - mean * mean)).squareRoot()

        let wanted = 24
        var remaining = wanted
        var total = 0
        var level = 255
        while level >= 0 && remaining > 0 {
            let take = min(histogram[level], remaining)
            total += take * level
            remaining -= take
            level -= 1
        }
        let taken = wanted - remaining
        let top = taken > 0 ? Double(total) / Double(taken) : 0
        return (top / max(contrast, 10), contrast)
    }
}

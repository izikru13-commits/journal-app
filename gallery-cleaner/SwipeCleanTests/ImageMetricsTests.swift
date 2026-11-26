import CoreImage
import XCTest
@testable import SwipeClean

/// Deterministic random numbers (SplitMix64) so the synthetic test images never change.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

enum TestImages {
    /// A busy, photo-like image: a vertical gradient plus random ellipses and rectangles.
    static func scene(seed: UInt64, width: Int = 600, height: Int = 800) -> CGImage {
        var rng = SeededGenerator(seed: seed)
        let space = CGColorSpaceCreateDeviceRGB()
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        func color() -> CGColor {
            CGColor(red: .random(in: 0...1, using: &rng), green: .random(in: 0...1, using: &rng),
                    blue: .random(in: 0...1, using: &rng), alpha: 1)
        }
        let gradient = CGGradient(colorsSpace: space, colors: [color(), color()] as CFArray, locations: [0, 1])!
        ctx.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        for _ in 0..<28 {
            ctx.setFillColor(color())
            let rect = CGRect(x: .random(in: -50...CGFloat(width), using: &rng),
                              y: .random(in: -50...CGFloat(height), using: &rng),
                              width: .random(in: 40...240, using: &rng),
                              height: .random(in: 40...240, using: &rng))
            if Bool.random(using: &rng) { ctx.fillEllipse(in: rect) } else { ctx.fill(rect) }
        }
        return ctx.makeImage()!
    }

    static func solid(gray: CGFloat, width: Int = 300, height: Int = 300) -> CGImage {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.setFillColor(CGColor(red: gray, green: gray, blue: gray, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()!
    }

    static func resized(_ image: CGImage, scale: CGFloat) -> CGImage {
        let w = Int(CGFloat(image.width) * scale)
        let h = Int(CGFloat(image.height) * scale)
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage()!
    }

    static func blurred(_ image: CGImage, sigma: Double) -> CGImage {
        let input = CIImage(cgImage: image)
        let output = input.clampedToExtent().applyingGaussianBlur(sigma: sigma).cropped(to: input.extent)
        return CIContext().createCGImage(output, from: input.extent)!
    }
}

final class ImageMetricsTests: XCTestCase {
    func testSameImageHasSameFingerprint() throws {
        let image = TestImages.scene(seed: 1)
        let a = try XCTUnwrap(ImageMetrics.fingerprint(image))
        let b = try XCTUnwrap(ImageMetrics.fingerprint(image))
        XCTAssertEqual(a.bitDistance(to: b), 0)
        XCTAssertEqual(a.colorDistance(to: b), 0)
        XCTAssertTrue(a.isDuplicate(of: b))
        XCTAssertEqual(a.words.count, ImageFingerprint.wordCount)
    }

    func testResizedCopyIsDuplicate() throws {
        let image = TestImages.scene(seed: 2)
        let original = try XCTUnwrap(ImageMetrics.fingerprint(image))
        let copy = try XCTUnwrap(ImageMetrics.fingerprint(TestImages.resized(image, scale: 0.6)))
        XCTAssertTrue(copy.isDuplicate(of: original),
                      "bits \(copy.bitDistance(to: original)), color \(copy.colorDistance(to: original))")
    }

    func testDifferentImagesAreNotDuplicates() throws {
        for seed in UInt64(10)..<UInt64(16) {
            let a = try XCTUnwrap(ImageMetrics.fingerprint(TestImages.scene(seed: seed)))
            let b = try XCTUnwrap(ImageMetrics.fingerprint(TestImages.scene(seed: seed + 100)))
            XCTAssertFalse(a.isDuplicate(of: b), "seeds \(seed) and \(seed + 100) should differ")
        }
    }

    func testBlurredPhotoIsBlurryAndSharpIsNot() throws {
        let sharp = TestImages.scene(seed: 3)
        let s = try XCTUnwrap(ImageMetrics.sharpness(sharp))
        XCTAssertFalse(ImageMetrics.isBlurry(sharpness: s.sharpness, contrast: s.contrast),
                       "sharp scene measured \(s.sharpness)")

        let b = try XCTUnwrap(ImageMetrics.sharpness(TestImages.blurred(sharp, sigma: 12)))
        XCTAssertTrue(ImageMetrics.isBlurry(sharpness: b.sharpness, contrast: b.contrast),
                      "blurred scene measured \(b.sharpness) (contrast \(b.contrast))")
        XCTAssertLessThan(b.sharpness, s.sharpness)
    }

    func testFlatImageIsNotBlurry() throws {
        let m = try XCTUnwrap(ImageMetrics.sharpness(TestImages.solid(gray: 0.5)))
        XCTAssertLessThan(m.contrast, 1)
        XCTAssertFalse(ImageMetrics.isBlurry(sharpness: m.sharpness, contrast: m.contrast))
    }

    func testFingerprintCodableRoundTrip() throws {
        let fp = ImageFingerprint(words: [0, 1, .max, 0xDEAD_BEEF, 42, 7, 1 << 63, 12345],
                                  red: 10, green: 200, blue: 255)
        let data = try JSONEncoder().encode(fp)
        XCTAssertEqual(try JSONDecoder().decode(ImageFingerprint.self, from: data), fp)
    }
}

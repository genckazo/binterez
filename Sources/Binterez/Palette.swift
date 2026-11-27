import AppKit

enum Palette {
    /// The most common, visibly different colours across some images.
    static func colors(from images: [CGImage], count: Int) -> [NSColor] {
        struct Bucket { var n = 0.0, r = 0.0, g = 0.0, b = 0.0 }
        var buckets: [Int: Bucket] = [:]
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for image in images {
            guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { continue }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let r = pixels[i], g = pixels[i + 1], b = pixels[i + 2]
                let key = Int(r >> 4) << 8 | Int(g >> 4) << 4 | Int(b >> 4)
                var bucket = buckets[key] ?? Bucket()
                bucket.n += 1
                bucket.r += Double(r)
                bucket.g += Double(g)
                bucket.b += Double(b)
                buckets[key] = bucket
            }
        }
        var picked: [(r: Double, g: Double, b: Double)] = []
        for bucket in buckets.values.sorted(by: { $0.n > $1.n }) {
            let c = (r: bucket.r / bucket.n / 255, g: bucket.g / bucket.n / 255, b: bucket.b / bucket.n / 255)
            let distinct = picked.allSatisfy { sqrt(pow($0.r - c.r, 2) + pow($0.g - c.g, 2) + pow($0.b - c.b, 2)) > 0.2 }
            if distinct { picked.append(c) }
            if picked.count == count { break }
        }
        return picked.map { NSColor(srgbRed: $0.r, green: $0.g, blue: $0.b, alpha: 1) }
    }
}

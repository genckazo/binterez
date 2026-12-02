import AppKit

// The on-disk format is documented in docs/SPEC.md. Keep the two in step.

enum Kind: String, Codable {
    case image, video, note, swatch, frame
}

struct Crop: Codable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    static let full = Crop(x: 0, y: 0, w: 1, h: 1)
    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

struct Item: Codable, Identifiable, Equatable {
    var id = UUID()
    var kind: Kind?
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var rotation: Double?
    var tags: [String]?
    var file: String?
    var poster: String?
    var source: String?
    var title: String?
    var storeLinks: StoreIngest.Links?
    var flipH: Bool?
    var flipV: Bool?
    var crop: Crop?
    var text: String?
    var fontSize: Double?
    var color: String?

    var type: Kind { kind ?? .image }
    var isMedia: Bool { type == .image || type == .video }
    var angle: Double { rotation ?? 0 }

    var rect: CGRect {
        get { CGRect(x: x, y: y, width: w, height: h) }
        set { x = newValue.minX; y = newValue.minY; w = newValue.width; h = newValue.height }
    }

    /// Axis-aligned box that contains the item after rotation.
    var bounds: CGRect {
        guard angle != 0 else { return rect }
        let transform = CGAffineTransform(translationX: rect.midX, y: rect.midY)
            .rotated(by: angle * .pi / 180)
            .translatedBy(x: -rect.midX, y: -rect.midY)
        return rect.applying(transform)
    }

    func contains(_ point: CGPoint) -> Bool {
        guard angle != 0 else { return rect.contains(point) }
        let radians = -angle * .pi / 180
        let dx = point.x - rect.midX, dy = point.y - rect.midY
        let local = CGPoint(x: rect.midX + dx * cos(radians) - dy * sin(radians),
                            y: rect.midY + dx * sin(radians) + dy * cos(radians))
        return rect.contains(local)
    }

    func matches(_ query: String) -> Bool {
        let q = query.lowercased()
        if tags?.contains(where: { $0.contains(q) }) == true { return true }
        if text?.lowercased().contains(q) == true { return true }
        if color?.lowercased().contains(q) == true { return true }
        return source?.lowercased().contains(q) == true
    }
}

struct Board: Codable, Identifiable, Equatable {
    var version = 2
    var id = UUID()
    var name: String
    var sort: Double = 0
    var modified: Double = Date().timeIntervalSince1970
    var background: String?
    var cornerRadius: Double?
    var gap: Double?
    var storeEnabled: Bool?
    var items: [Item] = []

    var radius: Double { cornerRadius ?? 6 }
    var spacing: Double { gap ?? 14 }

    var contentBounds: CGRect? {
        guard var box = items.first?.bounds else { return nil }
        for item in items.dropFirst() { box = box.union(item.bounds) }
        return box
    }
}

enum Layout {
    static let columnWidth: Double = 280
    static let columns = 4

    static func nextSpot(in board: Board) -> CGPoint {
        let step = columnWidth + board.spacing
        var bottoms = [Double](repeating: 0, count: columns)
        for item in board.items where item.type != .frame {
            let box = item.bounds
            let column = Int((box.midX / step).rounded(.down))
            guard bottoms.indices.contains(column) else { continue }
            bottoms[column] = max(bottoms[column], box.maxY + board.spacing)
        }
        let column = bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
        return CGPoint(x: Double(column) * step, y: bottoms[column])
    }

    static func tidy(_ board: inout Board) {
        let step = columnWidth + board.spacing
        var bottoms = [Double](repeating: 0, count: columns)
        for index in board.items.indices where board.items[index].type != .frame {
            let column = bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
            var item = board.items[index]
            let ratio = item.h / max(item.w, 1)
            item.rotation = nil
            item.w = columnWidth
            item.h = (columnWidth * ratio).rounded()
            item.x = Double(column) * step
            item.y = bottoms[column]
            bottoms[column] += item.h + board.spacing
            board.items[index] = item
        }
    }
}

extension NSColor {
    convenience init?(hex: String?) {
        guard let hex, hex.hasPrefix("#"), hex.count == 7, let value = UInt32(hex.dropFirst(), radix: 16) else { return nil }
        self.init(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
                  blue: CGFloat(value & 0xFF) / 255, alpha: 1)
    }

    var hex: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()),
                      Int((c.greenComponent * 255).rounded()), Int((c.blueComponent * 255).rounded()))
    }

    /// Black or white, whichever reads better on top of this colour.
    var readableText: NSColor {
        let c = usingColorSpace(.sRGB) ?? self
        let luminance = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
        return luminance > 0.6 ? NSColor(white: 0.1, alpha: 1) : .white
    }
}

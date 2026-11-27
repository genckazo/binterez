// The library folder format from docs/SPEC.md section 1, plus the pure geometry
// and masonry helpers. Foundation only, so it is shared by the app, the share
// extension and the unit tests.
import Foundation
import CoreGraphics

// MARK: - Loose JSON

/// Any JSON value. Used to carry fields this version does not know about, so
/// that rewriting a board never drops what a newer app wrote into it.
enum JSONValue: Codable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() {
            self = .null
        } else if let v = try? c.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? c.decode(Double.self) {
            self = .number(v)
        } else if let v = try? c.decode(String.self) {
            self = .string(v)
        } else if let v = try? c.decode([JSONValue].self) {
            self = .array(v)
        } else {
            self = .object(try c.decode([String: JSONValue].self))
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(_ string: String) { stringValue = string }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

private extension KeyedDecodingContainer where K == AnyKey {
    func double(_ key: String) -> Double? {
        let k = AnyKey(key)
        if let v = try? decode(Double.self, forKey: k) { return v.isFinite ? v : nil }
        if let s = try? decode(String.self, forKey: k), let v = Double(s), v.isFinite { return v }
        return nil
    }
    func string(_ key: String) -> String? { try? decode(String.self, forKey: AnyKey(key)) }
    func bool(_ key: String) -> Bool? { try? decode(Bool.self, forKey: AnyKey(key)) }

    func extras(excluding known: Set<String>) -> [String: JSONValue] {
        var out: [String: JSONValue] = [:]
        for key in allKeys where !known.contains(key.stringValue) {
            if let value = try? decode(JSONValue.self, forKey: key) { out[key.stringValue] = value }
        }
        return out
    }
}

private extension KeyedEncodingContainer where K == AnyKey {
    mutating func put(_ value: Double?, _ key: String) throws {
        if let value, value.isFinite { try encode(value, forKey: AnyKey(key)) }
    }
    mutating func put(_ value: String?, _ key: String) throws {
        if let value { try encode(value, forKey: AnyKey(key)) }
    }
    mutating func put(_ value: Bool?, _ key: String) throws {
        if let value { try encode(value, forKey: AnyKey(key)) }
    }
    mutating func put(extras: [String: JSONValue]) throws {
        for (key, value) in extras { try encode(value, forKey: AnyKey(key)) }
    }
}

// MARK: - Item

enum ItemKind: String {
    case image, video, note, swatch, frame
    /// A kind written by a newer app. Kept on disk, drawn as a placeholder.
    case unknown
}

struct Crop: Codable, Equatable {
    var x: Double
    var y: Double
    var w: Double
    var h: Double

    static let full = Crop(x: 0, y: 0, w: 1, h: 1)

    /// Clamped to the unit square and never empty, so it is safe to divide by.
    var sanitized: Crop {
        let cx = min(max(x, 0), 0.999)
        let cy = min(max(y, 0), 0.999)
        let cw = min(max(w, 0.001), 1 - cx)
        let ch = min(max(h, 0.001), 1 - cy)
        return Crop(x: cx, y: cy, w: cw, h: ch)
    }
}

struct Item: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    /// The raw `kind` string; nil when the file did not have one (= image).
    var kindRaw: String?
    var x: Double = 0
    var y: Double = 0
    var w: Double = Masonry.columnWidth
    var h: Double = Masonry.columnWidth
    var rotation: Double?
    var tags: [String]?

    var file: String?
    var source: String?
    var poster: String?
    var flipH: Bool?
    var flipV: Bool?
    var crop: Crop?
    var text: String?
    var fontSize: Double?
    var color: String?

    var extra: [String: JSONValue] = [:]

    private static let known: Set<String> = [
        "id", "kind", "x", "y", "w", "h", "rotation", "tags", "file", "source", "poster",
        "flipH", "flipV", "crop", "text", "fontSize", "color",
    ]

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        id = c.string("id") ?? UUID().uuidString
        kindRaw = c.string("kind")
        x = c.double("x") ?? 0
        y = c.double("y") ?? 0
        w = max(c.double("w") ?? Masonry.columnWidth, 1)
        h = max(c.double("h") ?? Masonry.columnWidth, 1)
        rotation = c.double("rotation")
        tags = try? c.decode([String].self, forKey: AnyKey("tags"))
        file = c.string("file")
        source = c.string("source")
        poster = c.string("poster")
        flipH = c.bool("flipH")
        flipV = c.bool("flipV")
        crop = try? c.decode(Crop.self, forKey: AnyKey("crop"))
        text = c.string("text")
        fontSize = c.double("fontSize")
        color = c.string("color")
        extra = c.extras(excluding: Item.known)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.put(extras: extra)
        try c.put(id, "id")
        try c.put(kindRaw, "kind")            // absent stays absent (= image)
        try c.put(x, "x")
        try c.put(y, "y")
        try c.put(w, "w")
        try c.put(h, "h")
        try c.put(rotation, "rotation")
        if let tags { try c.encode(tags, forKey: AnyKey("tags")) }
        try c.put(file, "file")
        try c.put(source, "source")
        try c.put(poster, "poster")
        try c.put(flipH, "flipH")
        try c.put(flipV, "flipV")
        if let crop { try c.encode(crop, forKey: AnyKey("crop")) }
        try c.put(text, "text")
        try c.put(fontSize, "fontSize")
        try c.put(color, "color")
    }

    var kind: ItemKind {
        guard let kindRaw else { return .image }
        return ItemKind(rawValue: kindRaw) ?? .unknown
    }

    static func image(file: String, pixelSize: CGSize, source: String?) -> Item {
        var item = Item()
        item.kindRaw = ItemKind.image.rawValue
        item.file = file
        item.source = source
        item.w = Masonry.columnWidth
        item.h = (Masonry.columnWidth * Double(pixelSize.height) / max(Double(pixelSize.width), 1)).rounded()
        return item
    }

    static func note(text: String, color: String?) -> Item {
        var item = Item()
        item.kindRaw = ItemKind.note.rawValue
        item.text = text
        item.color = color
        // Rough height for 16 pt text wrapped in a 280 pt column.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            .reduce(0) { $0 + max(1, Int((Double($1.count) / 30).rounded(.up))) }
        item.w = Masonry.columnWidth
        item.h = Double(max(lines, 1)) * 21 + 24
        return item
    }

    // MARK: Geometry (board points, y down)

    var rect: CGRect { CGRect(x: x, y: y, width: w, height: h) }
    var center: CGPoint { CGPoint(x: x + w / 2, y: y + h / 2) }
    var radians: Double { (rotation ?? 0) * .pi / 180 }

    /// Axis-aligned box around the rotated rectangle.
    var bounds: CGRect {
        let c = abs(cos(radians)), s = abs(sin(radians))
        let hw = (w * c + h * s) / 2, hh = (w * s + h * c) / 2
        return CGRect(x: center.x - hw, y: center.y - hh, width: hw * 2, height: hh * 2)
    }

    /// A board point expressed in the item's own unrotated frame, origin at its centre.
    func local(_ point: CGPoint) -> CGPoint {
        Geometry.rotate(CGPoint(x: point.x - center.x, y: point.y - center.y), by: -radians)
    }

    func contains(_ point: CGPoint, slop: Double = 0) -> Bool {
        let p = local(point)
        return abs(p.x) <= w / 2 + slop && abs(p.y) <= h / 2 + slop
    }

    /// Frames sit behind everything, so only their border and the title above
    /// the top edge take touches; the inside stays free for panning.
    func frameEdgeContains(_ point: CGPoint, band: Double) -> Bool {
        let p = local(point)
        let half = band / 2
        guard abs(p.x) <= w / 2 + half, p.y <= h / 2 + half, p.y >= -h / 2 - band * 1.5 else { return false }
        if p.y <= -h / 2 + half { return true }                       // top edge and title
        return abs(abs(p.x) - w / 2) <= half || abs(p.y - h / 2) <= half
    }
}

enum Geometry {
    /// Clockwise on screen for positive angles (y grows downward).
    static func rotate(_ p: CGPoint, by radians: Double) -> CGPoint {
        let c = cos(radians), s = sin(radians)
        return CGPoint(x: p.x * c - p.y * s, y: p.x * s + p.y * c)
    }
}

// MARK: - Board

struct Board: Codable, Identifiable, Equatable {
    static let currentVersion = 2
    static let defaultCornerRadius = 6.0
    static let defaultGap = 14.0

    var version: Int = Board.currentVersion
    var id: String = UUID().uuidString
    var name: String = "Moodboard"
    var sort: Double = 1
    var modified: Double = Date().timeIntervalSince1970
    var background: String?
    var cornerRadius: Double?
    var gap: Double?
    var items: [Item] = []

    var extra: [String: JSONValue] = [:]

    private static let known: Set<String> = [
        "version", "id", "name", "sort", "modified", "background", "cornerRadius", "gap", "items",
    ]

    init(name: String, sort: Double) {
        self.name = name
        self.sort = sort
    }

    /// Decodes one array element at a time so a single malformed item cannot
    /// make the whole board unreadable.
    private struct LossyItem: Decodable {
        var item: Item?
        init(from decoder: Decoder) throws { item = try? Item(from: decoder) }
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: AnyKey.self)
        version = Int(c.double("version") ?? Double(Board.currentVersion))
        id = c.string("id") ?? ""
        name = c.string("name") ?? "Untitled"
        sort = c.double("sort") ?? 0
        modified = c.double("modified") ?? 0
        background = c.string("background")
        cornerRadius = c.double("cornerRadius")
        gap = c.double("gap")
        items = ((try? c.decode([LossyItem].self, forKey: AnyKey("items"))) ?? []).compactMap(\.item)
        extra = c.extras(excluding: Board.known)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: AnyKey.self)
        try c.put(extras: extra)
        try c.encode(max(version, Board.currentVersion), forKey: AnyKey("version"))
        try c.put(id, "id")
        try c.put(name, "name")
        try c.put(sort, "sort")
        try c.put(modified, "modified")
        try c.put(background, "background")
        try c.put(cornerRadius, "cornerRadius")
        try c.put(gap, "gap")
        try c.encode(items, forKey: AnyKey("items"))
    }

    var effectiveGap: Double { max(gap ?? Board.defaultGap, 0) }
    var effectiveCornerRadius: Double { max(cornerRadius ?? Board.defaultCornerRadius, 0) }

    /// Box around every item, or nil for an empty board.
    var contentBounds: CGRect? {
        items.reduce(nil as CGRect?) { box, item in box.map { $0.union(item.bounds) } ?? item.bounds }
    }

    /// Media file names this board keeps alive (files and posters).
    var referencedFiles: Set<String> {
        var out = Set<String>()
        for item in items {
            if let f = item.file { out.insert(f) }
            if let p = item.poster { out.insert(p) }
        }
        return out
    }

    /// Frames are drawn behind everything else; otherwise array order is z-order.
    var drawOrder: [Item] {
        items.filter { $0.kind == .frame } + items.filter { $0.kind != .frame }
    }

    static func decode(_ data: Data, fileID: String? = nil) throws -> Board {
        var board = try JSONDecoder().decode(Board.self, from: data)
        if let fileID, !fileID.isEmpty { board.id = fileID }      // "id equals the file name"
        if board.id.isEmpty { board.id = UUID().uuidString }
        return board
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

// MARK: - Masonry

/// Auto-placement from the spec: 4 columns of width 280 separated by the
/// board's gap; a new item goes to the bottom of the shortest column.
enum Masonry {
    static let columnWidth = 280.0
    static let columns = 4

    static func columnBottoms(of items: [Item], gap: Double) -> [Double] {
        let step = columnWidth + gap
        var bottoms = [Double](repeating: 0, count: columns)
        for item in items where item.kind != .frame {
            let column = Int((item.center.x / step).rounded(.down))
            guard bottoms.indices.contains(column) else { continue }
            bottoms[column] = max(bottoms[column], item.bounds.maxY + gap)
        }
        return bottoms
    }

    /// Top-left corner for the next new item.
    static func nextSpot(in items: [Item], gap: Double) -> CGPoint {
        let bottoms = columnBottoms(of: items, gap: gap)
        let column = bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
        return CGPoint(x: Double(column) * (columnWidth + gap), y: bottoms[column])
    }

    /// Scales the item to column width (keeping its aspect) and puts it on the next spot.
    static func place(_ item: inout Item, in items: [Item], gap: Double) {
        let ratio = item.h / max(item.w, 1)
        item.w = columnWidth
        item.h = max((columnWidth * ratio).rounded(), 1)
        let spot = nextSpot(in: items, gap: gap)
        item.x = spot.x
        item.y = spot.y
    }

    /// Tidy: re-flows every item except frames into the columns, in z-order.
    static func tidy(_ items: [Item], gap: Double) -> [Item] {
        let step = columnWidth + gap
        var bottoms = [Double](repeating: 0, count: columns)
        var out = items
        for index in out.indices where out[index].kind != .frame {
            let column = bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
            let ratio = out[index].h / max(out[index].w, 1)
            out[index].w = columnWidth
            out[index].h = max((columnWidth * ratio).rounded(), 1)
            out[index].x = Double(column) * step
            out[index].y = bottoms[column]
            out[index].rotation = nil
            bottoms[column] += out[index].h + gap
        }
        return out
    }
}

// MARK: - Colours

struct RGB: Equatable {
    var r: Double
    var g: Double
    var b: Double

    /// Accepts `#RRGGBB`, `RRGGBB`, `#RGB` and `#RRGGBBAA` (alpha ignored).
    init?(hex: String?) {
        guard var s = hex?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        if s.hasPrefix("#") { s.removeFirst() }
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        if s.count == 8 { s = String(s.prefix(6)) }
        guard s.count == 6, let value = UInt32(s, radix: 16) else { return nil }
        r = Double((value >> 16) & 0xFF) / 255
        g = Double((value >> 8) & 0xFF) / 255
        b = Double(value & 0xFF) / 255
    }

    var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }
    var isDark: Bool { luminance < 0.5 }

    var hex: String {
        String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }
}

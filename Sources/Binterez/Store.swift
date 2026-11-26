import AppKit
import Combine
import ImageIO
import UniformTypeIdentifiers

struct Item: Codable, Identifiable, Equatable {
    var id = UUID()
    var file: String
    var x: Double
    var y: Double
    var w: Double
    var h: Double
    var source: String?

    var rect: CGRect {
        get { CGRect(x: x, y: y, width: w, height: h) }
        set { x = newValue.minX; y = newValue.minY; w = newValue.width; h = newValue.height }
    }
}

struct Board: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var items: [Item] = []
}

private struct Saved: Codable {
    var boards: [Board]
    var current: UUID
}

enum Layout {
    static let columnWidth: Double = 280
    static let gap: Double = 14
    static let columns = 4
}

@MainActor
final class Store: ObservableObject {
    static let shared = Store()

    @Published var boards: [Board] { didSet { changed.send(); scheduleSave() } }
    @Published var currentID: UUID { didSet { changed.send(); scheduleSave() } }

    /// Fires after any change, so the canvas can redraw.
    let changed = PassthroughSubject<Void, Never>()
    /// Fires with the id of an item that just landed on the current board.
    let slapped = PassthroughSubject<UUID, Never>()

    let root: URL
    var imagesDir: URL { root.appendingPathComponent("images", isDirectory: true) }
    private var stateFile: URL { root.appendingPathComponent("boards.json") }
    private var saveTask: Task<Void, Never>?

    private init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        if let custom = ProcessInfo.processInfo.environment["BINTEREZ_HOME"] {
            root = URL(fileURLWithPath: custom, isDirectory: true)
        } else {
            root = support.appendingPathComponent("Binterez", isDirectory: true)
        }
        try? FileManager.default.createDirectory(
            at: root.appendingPathComponent("images"), withIntermediateDirectories: true)

        if let data = try? Data(contentsOf: root.appendingPathComponent("boards.json")),
           let saved = try? JSONDecoder().decode(Saved.self, from: data),
           !saved.boards.isEmpty {
            boards = saved.boards
            currentID = saved.boards.contains { $0.id == saved.current } ? saved.current : saved.boards[0].id
        } else {
            let first = Board(name: "Moodboard")
            boards = [first]
            currentID = first.id
        }
    }

    // MARK: Boards

    var currentIndex: Int { boards.firstIndex { $0.id == currentID } ?? 0 }
    var current: Board { boards[currentIndex] }

    func addBoard() {
        let board = Board(name: "Board \(boards.count + 1)")
        boards.append(board)
        currentID = board.id
    }

    func deleteBoard(_ id: UUID) {
        guard boards.count > 1, let index = boards.firstIndex(where: { $0.id == id }) else { return }
        let files = boards[index].items.map(\.file)
        if currentID == id {
            currentID = boards[index == 0 ? 1 : index - 1].id
        }
        boards.remove(at: index)
        files.forEach(removeFileIfUnused)
    }

    // MARK: Items

    func url(for item: Item) -> URL { imagesDir.appendingPathComponent(item.file) }

    /// Adds an image to the current board. With no `center`, it lands in the shortest masonry column.
    @discardableResult
    func addImage(data: Data, source: String?, center: CGPoint? = nil) -> UUID? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let size = ImageCache.pixelSize(src), size.width > 0, size.height > 0 else { return nil }
        let ext = (CGImageSourceGetType(src) as String?)
            .flatMap { UTType($0)?.preferredFilenameExtension } ?? "png"
        let id = UUID()
        let file = "\(id.uuidString).\(ext)"
        do { try data.write(to: imagesDir.appendingPathComponent(file)) } catch { return nil }

        let w = Layout.columnWidth
        let h = (w * size.height / size.width).rounded()
        var item = Item(id: id, file: file, x: 0, y: 0, w: w, h: h, source: source)
        if let center {
            item.x = center.x - w / 2
            item.y = center.y - h / 2
        } else {
            let spot = nextMasonrySpot(in: current.items)
            item.x = spot.x
            item.y = spot.y
        }
        boards[currentIndex].items.append(item)
        slapped.send(id)
        return id
    }

    private func nextMasonrySpot(in items: [Item]) -> CGPoint {
        let step = Layout.columnWidth + Layout.gap
        var bottoms = [Double](repeating: 0, count: Layout.columns)
        for item in items {
            let column = Int(((item.x + item.w / 2) / step).rounded(.down))
            guard bottoms.indices.contains(column) else { continue }
            bottoms[column] = max(bottoms[column], item.y + item.h + Layout.gap)
        }
        let column = bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
        return CGPoint(x: Double(column) * step, y: bottoms[column])
    }

    func tidy() {
        let step = Layout.columnWidth + Layout.gap
        var bottoms = [Double](repeating: 0, count: Layout.columns)
        var items = current.items
        for index in items.indices {
            let column = bottoms.indices.min { bottoms[$0] < bottoms[$1] } ?? 0
            let ratio = items[index].h / max(items[index].w, 1)
            items[index].w = Layout.columnWidth
            items[index].h = (Layout.columnWidth * ratio).rounded()
            items[index].x = Double(column) * step
            items[index].y = bottoms[column]
            bottoms[column] += items[index].h + Layout.gap
        }
        boards[currentIndex].items = items
    }

    func setRect(_ rect: CGRect, for id: UUID) {
        guard let index = current.items.firstIndex(where: { $0.id == id }) else { return }
        boards[currentIndex].items[index].rect = rect
    }

    func bringToFront(_ id: UUID) {
        guard let index = current.items.firstIndex(where: { $0.id == id }),
              index != current.items.count - 1 else { return }
        var items = current.items
        items.append(items.remove(at: index))
        boards[currentIndex].items = items
    }

    func deleteItem(_ id: UUID) {
        guard let index = current.items.firstIndex(where: { $0.id == id }) else { return }
        let file = current.items[index].file
        boards[currentIndex].items.remove(at: index)
        removeFileIfUnused(file)
    }

    private func removeFileIfUnused(_ file: String) {
        let used = boards.contains { $0.items.contains { $0.file == file } }
        if !used { try? FileManager.default.removeItem(at: imagesDir.appendingPathComponent(file)) }
    }

    // MARK: Persistence

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    func saveNow() {
        guard let data = try? JSONEncoder().encode(Saved(boards: boards, current: currentID)) else { return }
        try? data.write(to: stateFile, options: .atomic)
    }
}

/// Decoded, downsampled images for drawing on the canvas.
enum ImageCache {
    private static var cache: [String: CGImage] = [:]

    static func pixelSize(_ src: CGImageSource) -> CGSize? {
        guard let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Double,
              let h = props[kCGImagePropertyPixelHeight] as? Double else { return nil }
        let orientation = props[kCGImagePropertyOrientation] as? Int ?? 1
        return orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
    }

    static func load(_ url: URL, maxPixels: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary)
    }

    static func image(for url: URL) -> CGImage? {
        let key = url.lastPathComponent
        if let hit = cache[key] { return hit }
        let image = load(url, maxPixels: 1400)
        cache[key] = image
        return image
    }
}

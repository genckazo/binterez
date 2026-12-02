import AppKit
import Combine
import ImageIO
import OSLog
import UniformTypeIdentifiers

/// The library: boards on disk (one JSON file each, see docs/SPEC.md), undo history, and all edits.
@MainActor
final class Store: ObservableObject {
    static let shared = Store()
    private static let ingestLog = Logger(subsystem: "local.binterez.app", category: "StoreIngest")

    @Published private(set) var boards: [Board] = []
    @Published var currentID = UUID() {
        didSet {
            UserDefaults.standard.set(currentID.uuidString, forKey: "currentBoard")
            changed.send()
        }
    }
    @Published var search = "" { didSet { changed.send() } }
    @Published private(set) var root: URL

    /// Fires after any change, so the canvas can redraw.
    let changed = PassthroughSubject<Void, Never>()
    /// Fires with ids of items that just landed on the current board.
    let slapped = PassthroughSubject<[UUID], Never>()

    var boardsDir: URL { root.appendingPathComponent("boards", isDirectory: true) }
    var imagesDir: URL { root.appendingPathComponent("images", isDirectory: true) }

    private var undoStacks: [UUID: [Board]] = [:]
    private var redoStacks: [UUID: [Board]] = [:]
    private var dirty = Set<UUID>()
    private var saveTask: Task<Void, Never>?
    private var watcher: DispatchSourceFileSystemObject?
    private var reloadTask: Task<Void, Never>?

    static var localRoot: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Binterez", isDirectory: true)
    }

    static var iCloudRoot: URL? {
        let drive = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        guard FileManager.default.fileExists(atPath: drive.path) else { return nil }
        return drive.appendingPathComponent("Binterez", isDirectory: true)
    }

    private init() {
        if let custom = ProcessInfo.processInfo.environment["BINTEREZ_HOME"] {
            root = URL(fileURLWithPath: custom, isDirectory: true)
        } else if let saved = UserDefaults.standard.string(forKey: "libraryPath") {
            root = URL(fileURLWithPath: saved, isDirectory: true)
        } else {
            root = Self.localRoot
        }
        open()
    }

    // MARK: Loading

    private func open() {
        let fm = FileManager.default
        try? fm.createDirectory(at: boardsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        undoStacks = [:]
        redoStacks = [:]
        dirty = []

        var loaded = readBoards()
        if loaded.isEmpty { loaded = migrateLegacy() }
        if loaded.isEmpty {
            let first = Board(name: "Moodboard", sort: 1)
            loaded = [first]
            dirty.insert(first.id)
        }
        boards = loaded.sorted { $0.sort < $1.sort }
        let saved = UserDefaults.standard.string(forKey: "currentBoard").flatMap(UUID.init)
        currentID = boards.first { $0.id == saved }?.id ?? boards[0].id
        saveNow()
        collectGarbage()
        watch()
        changed.send()
    }

    private func readBoards() -> [Board] {
        let files = (try? FileManager.default.contentsOfDirectory(at: boardsDir, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap {
            guard let data = try? Data(contentsOf: $0) else { return nil }
            return try? JSONDecoder().decode(Board.self, from: data)
        }
    }

    /// Version 1 kept everything in one boards.json.
    private func migrateLegacy() -> [Board] {
        struct OldItem: Codable { var id: UUID; var file: String; var x, y, w, h: Double; var source: String? }
        struct OldBoard: Codable { var id: UUID; var name: String; var items: [OldItem] }
        struct Old: Codable { var boards: [OldBoard] }
        guard let data = try? Data(contentsOf: root.appendingPathComponent("boards.json")),
              let old = try? JSONDecoder().decode(Old.self, from: data) else { return [] }
        let migrated = old.boards.enumerated().map { index, board in
            Board(id: board.id, name: board.name, sort: Double(index + 1), items: board.items.map {
                Item(id: $0.id, kind: .image, x: $0.x, y: $0.y, w: $0.w, h: $0.h, file: $0.file, source: $0.source)
            })
        }
        migrated.forEach { dirty.insert($0.id) }
        return migrated
    }

    private func watch() {
        watcher?.cancel()
        let fd = Darwin.open(boardsDir.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .rename, .delete], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.scheduleReload() }
        }
        source.setCancelHandler { close(fd) }
        source.resume()
        watcher = source
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            if !Task.isCancelled { self?.reloadFromDisk() }
        }
    }

    /// Pick up edits made by another device (or another copy of the app).
    func reloadFromDisk() {
        let onDisk = readBoards()
        guard !onDisk.isEmpty else { return }
        var next = boards
        var touched = false
        for board in onDisk {
            if let index = next.firstIndex(where: { $0.id == board.id }) {
                if board.modified > next[index].modified, board != next[index], !dirty.contains(board.id) {
                    next[index] = board
                    undoStacks[board.id] = nil
                    redoStacks[board.id] = nil
                    touched = true
                }
            } else {
                next.append(board)
                touched = true
            }
        }
        let ids = Set(onDisk.map(\.id))
        let removed = next.filter { !ids.contains($0.id) && !dirty.contains($0.id) }
        if !removed.isEmpty, next.count > removed.count {
            next.removeAll { board in removed.contains { $0.id == board.id } }
            touched = true
        }
        guard touched else { return }
        boards = next.sorted { $0.sort < $1.sort }
        if !boards.contains(where: { $0.id == currentID }) { currentID = boards[0].id }
        changed.send()
    }

    // MARK: Saving

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    func saveNow() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        for id in dirty {
            guard let board = boards.first(where: { $0.id == id }), let data = try? encoder.encode(board) else { continue }
            try? data.write(to: boardsDir.appendingPathComponent("\(id.uuidString).json"), options: .atomic)
        }
        dirty = []
    }

    /// Remove media that no board uses any more. Recent files are kept in case another
    /// device has uploaded the picture but not yet the board that uses it.
    private func collectGarbage() {
        var used = Set<String>()
        for board in boards {
            for item in board.items {
                if let file = item.file { used.insert(file) }
                if let poster = item.poster { used.insert(poster) }
            }
        }
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: imagesDir, includingPropertiesForKeys: keys)) ?? []
        let cutoff = Date().addingTimeInterval(-86_400)
        for file in files where !used.contains(file.lastPathComponent) {
            let date = (try? file.resourceValues(forKeys: Set(keys)))?.contentModificationDate ?? Date()
            if date < cutoff { try? FileManager.default.removeItem(at: file) }
        }
    }

    // MARK: Library location

    /// Copies this library's boards and media into `destination` (without overwriting), then switches to it.
    func moveLibrary(to destination: URL?) {
        let target = destination ?? Self.localRoot
        guard target.standardizedFileURL != root.standardizedFileURL else { return }
        saveNow()
        let fm = FileManager.default
        for folder in ["boards", "images"] {
            let from = root.appendingPathComponent(folder), to = target.appendingPathComponent(folder)
            try? fm.createDirectory(at: to, withIntermediateDirectories: true)
            for file in (try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)) ?? [] {
                let copy = to.appendingPathComponent(file.lastPathComponent)
                if !fm.fileExists(atPath: copy.path) { try? fm.copyItem(at: file, to: copy) }
            }
        }
        if destination == nil {
            UserDefaults.standard.removeObject(forKey: "libraryPath")
        } else {
            UserDefaults.standard.set(target.path, forKey: "libraryPath")
        }
        root = target
        ImageCache.clear()
        open()
    }

    // MARK: Boards

    var currentIndex: Int { boards.firstIndex { $0.id == currentID } ?? 0 }
    var current: Board { boards[currentIndex] }

    func board(_ id: UUID?) -> Board? {
        guard let id else { return current }
        return boards.first { $0.id == id }
    }

    @discardableResult
    func addBoard(_ board: Board? = nil) -> UUID {
        var board = board ?? Board(name: "Board \(boards.count + 1)")
        board.sort = (boards.map(\.sort).max() ?? 0) + 1
        board.modified = Date().timeIntervalSince1970
        boards.append(board)
        dirty.insert(board.id)
        scheduleSave()
        currentID = board.id
        return board.id
    }

    func renameBoard(_ id: UUID, to name: String) {
        edit(id, undoable: false) { $0.name = name }
    }

    func deleteBoard(_ id: UUID) {
        guard boards.count > 1, let index = boards.firstIndex(where: { $0.id == id }) else { return }
        if currentID == id { currentID = boards[index == 0 ? 1 : index - 1].id }
        boards.remove(at: index)
        dirty.remove(id)
        undoStacks[id] = nil
        redoStacks[id] = nil
        try? FileManager.default.removeItem(at: boardsDir.appendingPathComponent("\(id.uuidString).json"))
        changed.send()
    }

    // MARK: Editing

    /// Every change to a board goes through here so it is saved, synced and undoable.
    func edit(_ id: UUID? = nil, undoable: Bool = true, _ body: (inout Board) -> Void) {
        guard let index = boards.firstIndex(where: { $0.id == (id ?? currentID) }) else { return }
        let before = boards[index]
        var after = before
        body(&after)
        guard after != before else { return }
        if undoable {
            undoStacks[before.id, default: []].append(before)
            if undoStacks[before.id]!.count > 100 { undoStacks[before.id]!.removeFirst() }
            redoStacks[before.id] = nil
        }
        after.modified = Date().timeIntervalSince1970
        boards[index] = after
        dirty.insert(after.id)
        scheduleSave()
        changed.send()
    }

    var canUndo: Bool { !(undoStacks[currentID] ?? []).isEmpty }
    var canRedo: Bool { !(redoStacks[currentID] ?? []).isEmpty }

    func undo() { step(from: \.undoStacks, to: \.redoStacks) }
    func redo() { step(from: \.redoStacks, to: \.undoStacks) }

    private func step(from: ReferenceWritableKeyPath<Store, [UUID: [Board]]>,
                      to: ReferenceWritableKeyPath<Store, [UUID: [Board]]>) {
        let index = currentIndex
        guard var snapshot = self[keyPath: from][currentID]?.popLast() else { return NSSound.beep() }
        self[keyPath: to][currentID, default: []].append(boards[index])
        snapshot.modified = Date().timeIntervalSince1970
        boards[index] = snapshot
        dirty.insert(snapshot.id)
        scheduleSave()
        changed.send()
    }

    // MARK: Adding things

    func url(for file: String) -> URL { imagesDir.appendingPathComponent(file) }

    /// Writes media into the library and returns its file name and pixel size.
    func storeImage(_ data: Data) -> (file: String, size: CGSize)? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let size = ImageCache.pixelSize(src), size.width > 0, size.height > 0 else { return nil }
        let ext = (CGImageSourceGetType(src) as String?).flatMap { UTType($0)?.preferredFilenameExtension } ?? "png"
        let file = "\(UUID().uuidString).\(ext)"
        do { try data.write(to: url(for: file)) } catch { return nil }
        return (file, size)
    }

    private func place(_ item: inout Item, in board: Board, center: CGPoint?) {
        if let center {
            item.x = center.x - item.w / 2
            item.y = center.y - item.h / 2
        } else {
            let spot = Layout.nextSpot(in: board)
            item.x = spot.x
            item.y = spot.y
        }
    }

    @discardableResult
    func addImage(data: Data, source: String?, title: String? = nil, center: CGPoint? = nil,
                  board: UUID? = nil, video: Data? = nil) -> UUID? {
        guard let target = self.board(board), let stored = storeImage(data) else { return nil }
        let w = Layout.columnWidth
        let pinTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        var item = Item(kind: .image, x: 0, y: 0, w: w, h: (w * stored.size.height / stored.size.width).rounded(),
                        file: stored.file, source: source, title: pinTitle?.isEmpty == false ? pinTitle : nil)
        if let video {
            let name = "\(UUID().uuidString).mp4"
            if (try? video.write(to: url(for: name))) != nil {
                item.kind = .video
                item.poster = stored.file
                item.file = name
            }
        }
        guard let id = add(item, center: center, board: target.id) else { return nil }
        publishPin(item, image: data, imageFile: stored.file, board: target)
        return id
    }

    private func publishPin(_ item: Item, image: Data, imageFile: String, board: Board) {
        let defaults = UserDefaults.standard
        let storeEnabled = board.storeEnabled == true
        guard StoreIngest.shouldPublish(enabled: defaults.object(forKey: StoreIngest.enabledKey) as? Bool ?? true,
                                        autoSync: defaults.bool(forKey: StoreIngest.autoSyncKey),
                                        storeEnabledBoard: storeEnabled) else { return }
        let baseURL = defaults.string(forKey: StoreIngest.baseURLKey) ?? StoreIngest.defaultBaseURL
        let pin = StoreIngest.Pin(
            pinId: item.id, title: item.title ?? "Untitled Pin",
            sourceUrl: item.source.flatMap(StoreIngest.webURL)?.absoluteString,
            image: .init(fileName: imageFile,
                         contentType: UTType(filenameExtension: URL(fileURLWithPath: imageFile).pathExtension)?
                            .preferredMIMEType ?? "application/octet-stream",
                         dataBase64: image),
            board: .init(id: board.id, name: board.name, storeEnabled: storeEnabled)
        )
        Task { [weak self] in
            do {
                let links = try await StoreIngest.publish(pin, baseURL: baseURL)
                self?.applyStoreLinks(links, pinID: pin.pinId, boardID: pin.board.id)
            } catch {
                Self.ingestLog.error("Store publishing failed for pin \(pin.pinId.uuidString, privacy: .public): \(error.localizedDescription, privacy: .private)")
            }
        }
    }

    private func applyStoreLinks(_ links: StoreIngest.Links, pinID: UUID, boardID: UUID) {
        func apply(to board: inout Board) {
            guard let index = board.items.firstIndex(where: { $0.id == pinID }) else { return }
            board.items[index].storeLinks = links
        }
        if var snapshots = undoStacks[boardID] {
            for index in snapshots.indices { apply(to: &snapshots[index]) }
            undoStacks[boardID] = snapshots
        }
        if var snapshots = redoStacks[boardID] {
            for index in snapshots.indices { apply(to: &snapshots[index]) }
            redoStacks[boardID] = snapshots
        }
        edit(boardID, undoable: false) { apply(to: &$0) }
    }

    @discardableResult
    func add(_ item: Item, center: CGPoint? = nil, board: UUID? = nil) -> UUID? {
        var item = item
        let target = board ?? currentID
        edit(target) { board in
            self.place(&item, in: board, center: center)
            if item.type == .frame { board.items.insert(item, at: 0) } else { board.items.append(item) }
        }
        if target == currentID { slapped.send([item.id]) }
        return item.id
    }

    func addNote(sticky: Bool, center: CGPoint?) -> UUID? {
        add(Item(kind: .note, x: 0, y: 0, w: 220, h: 60, text: sticky ? "Note" : "Label",
                 fontSize: sticky ? 15 : 28, color: sticky ? "#FFE680" : nil), center: center)
    }

    func addFrame(around rect: CGRect?, center: CGPoint?) -> UUID? {
        var item = Item(kind: .frame, x: 0, y: 0, w: 600, h: 440, text: "Section")
        if let rect {
            item.rect = rect.insetBy(dx: -24, dy: -24)
            let id = item.id
            edit { $0.items.insert(item, at: 0) }
            return id
        }
        return add(item, center: center)
    }

    func addSwatches(_ colors: [NSColor], below rect: CGRect) -> [UUID] {
        let size = 64.0, gap = 8.0
        let items = colors.enumerated().map { index, color in
            Item(kind: .swatch, x: rect.minX + Double(index) * (size + gap), y: rect.maxY + 14,
                 w: size, h: size + 22, color: color.hex)
        }
        edit { $0.items.append(contentsOf: items) }
        slapped.send(items.map(\.id))
        return items.map(\.id)
    }
}

/// Decoded, downsampled images for drawing on the canvas.
enum ImageCache {
    private static var cache: [String: CGImage] = [:]

    static func clear() { cache = [:] }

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
        let image = load(url, maxPixels: 1600)
        cache[key] = image
        return image
    }

    /// Frames and timing for an animated GIF, or nil if the file is a still image.
    static func animation(for url: URL) -> (frames: [CGImage], duration: Double)? {
        guard url.pathExtension.lowercased() == "gif",
              let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let count = CGImageSourceGetCount(src)
        guard count > 1 else { return nil }
        let stride = max(1, count / 80)
        var frames: [CGImage] = []
        var duration = 0.0
        for index in 0..<count {
            let props = CGImageSourceCopyPropertiesAtIndex(src, index, nil) as? [CFString: Any]
            let gif = props?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            let delay = (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double)
                ?? (gif?[kCGImagePropertyGIFDelayTime] as? Double) ?? 0.1
            duration += delay < 0.02 ? 0.1 : delay
            if index % stride == 0,
               let frame = CGImageSourceCreateThumbnailAtIndex(src, index, [
                   kCGImageSourceCreateThumbnailFromImageAlways: true,
                   kCGImageSourceThumbnailMaxPixelSize: 700,
               ] as CFDictionary) {
                frames.append(frame)
            }
        }
        return frames.count > 1 ? (frames, duration) : nil
    }
}

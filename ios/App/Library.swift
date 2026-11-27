// The library folder on disk and the in-memory copy of it.
//
//   LibraryFiles  – coordinated file access to one library folder (any thread)
//   Library       – the observable store the UI talks to (main actor)
//   ImageCache    – downsampled images for the canvas and the list
import AVFoundation
import ImageIO
import SwiftUI
import UIKit

// MARK: - Files

enum MediaState: Equatable {
    case loading
    case ready
    /// The file exists in iCloud but has not been downloaded to this device yet.
    case downloading
    case missing
}

/// Coordinated access to one library folder. All reads and writes go through
/// NSFileCoordinator so they cooperate with iCloud Drive's sync daemon.
struct LibraryFiles: @unchecked Sendable {
    let root: URL
    /// Passed to the coordinator so our own writes do not come back as change notifications.
    var presenter: NSFilePresenter?

    var boardsDir: URL { root.appendingPathComponent("boards", isDirectory: true) }
    var imagesDir: URL { root.appendingPathComponent("images", isDirectory: true) }
    func boardURL(_ id: String) -> URL { boardsDir.appendingPathComponent("\(id).json") }
    func mediaURL(_ name: String) -> URL {
        // lastPathComponent: a file name from a board must never escape images/.
        imagesDir.appendingPathComponent((name as NSString).lastPathComponent)
    }

    struct Snapshot {
        var boards: [Board] = []
        /// Board ids whose file is still in iCloud (download requested).
        var pending: Set<String> = []
        /// False when the folder could not be listed at all; nothing may be inferred from it.
        var listed = false
    }

    // MARK: Coordination helpers

    private func coordinate<T>(reading url: URL, options: NSFileCoordinator.ReadingOptions = [],
                               _ body: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator(filePresenter: presenter).coordinate(readingItemAt: url, options: options,
                                                               error: &coordinationError) { actual in
            result = Result { try body(actual) }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw CocoaError(.fileReadUnknown) }
        return try result.get()
    }

    private func coordinate(writing url: URL, options: NSFileCoordinator.WritingOptions,
                            _ body: (URL) throws -> Void) throws {
        var coordinationError: NSError?
        var result: Result<Void, Error>?
        NSFileCoordinator(filePresenter: presenter).coordinate(writingItemAt: url, options: options,
                                                               error: &coordinationError) { actual in
            result = Result { try body(actual) }
        }
        if let coordinationError { throw coordinationError }
        try result?.get()
    }

    // MARK: iCloud download state

    /// `.name.icloud` is how older systems list a file that is not downloaded.
    private static func placeholderTarget(_ name: String) -> String? {
        guard name.hasPrefix("."), name.hasSuffix(".icloud") else { return nil }
        return String(name.dropFirst().dropLast(".icloud".count))
    }

    private static func placeholderURL(for url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
    }

    /// True when the file's contents are on this device (always true outside iCloud).
    static func isDownloaded(_ url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isUbiquitousItemKey, .ubiquitousItemDownloadingStatusKey]),
              values.isUbiquitousItem == true, let status = values.ubiquitousItemDownloadingStatus else { return true }
        return status != .notDownloaded
    }

    static func requestDownload(_ url: URL) {
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
    }

    // MARK: Boards

    func prepare() throws {
        for dir in [boardsDir, imagesDir] where !FileManager.default.fileExists(atPath: dir.path) {
            try coordinate(writing: dir, options: []) {
                try FileManager.default.createDirectory(at: $0, withIntermediateDirectories: true)
            }
        }
    }

    var looksLikeLibrary: Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: boardsDir.path, isDirectory: &isDir) && isDir.boolValue
    }

    func boardFileNames() -> [String]? {
        try? coordinate(reading: boardsDir, options: .withoutChanges) {
            try FileManager.default.contentsOfDirectory(atPath: $0.path)
        }
    }

    func readBoards() -> Snapshot {
        var snapshot = Snapshot()
        guard let names = boardFileNames() else { return snapshot }
        snapshot.listed = true
        for name in names {
            if let target = Self.placeholderTarget(name), target.hasSuffix(".json") {
                Self.requestDownload(boardsDir.appendingPathComponent(target))
                snapshot.pending.insert(String(target.dropLast(5)))
                continue
            }
            guard name.hasSuffix(".json"), !name.hasPrefix(".") else { continue }
            let id = String(name.dropLast(5))
            let url = boardsDir.appendingPathComponent(name)
            guard Self.isDownloaded(url) else {
                Self.requestDownload(url)
                snapshot.pending.insert(id)
                continue
            }
            do {
                let data = try coordinate(reading: url) { try Data(contentsOf: $0) }
                snapshot.boards.append(try Board.decode(data, fileID: id))
            } catch {
                // Half-synced or damaged: keep whatever we have in memory and look again later.
                snapshot.pending.insert(id)
            }
        }
        return snapshot
    }

    /// Atomic write: temp file, then rename.
    func write(_ board: Board) throws {
        let data = try board.encoded()
        try coordinate(writing: boardURL(board.id), options: .forReplacing) { url in
            do {
                try data.write(to: url, options: .atomic)
            } catch {
                // Some file providers refuse the system's replacement directory; do it by hand.
                let temp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
                try data.write(to: temp)
                if FileManager.default.fileExists(atPath: url.path) {
                    _ = try FileManager.default.replaceItemAt(url, withItemAt: temp)
                } else {
                    try FileManager.default.moveItem(at: temp, to: url)
                }
            }
        }
    }

    func deleteBoard(_ id: String) throws {
        let url = boardURL(id)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try coordinate(writing: url, options: .forDeleting) { try FileManager.default.removeItem(at: $0) }
    }

    // MARK: Media

    func writeMedia(_ data: Data, name: String) throws {
        try coordinate(writing: mediaURL(name), options: .forReplacing) { try data.write(to: $0, options: .atomic) }
    }

    func readMedia(_ name: String) throws -> Data {
        try coordinate(reading: mediaURL(name)) { try Data(contentsOf: $0) }
    }

    func mediaExists(_ name: String) -> Bool {
        let url = mediaURL(name)
        return FileManager.default.fileExists(atPath: url.path)
            || FileManager.default.fileExists(atPath: Self.placeholderURL(for: url).path)
    }

    /// Where a media file stands; asks iCloud for it when it is not here yet.
    func mediaState(_ name: String) -> MediaState {
        let url = mediaURL(name)
        if FileManager.default.fileExists(atPath: url.path) {
            if Self.isDownloaded(url) { return .ready }
            Self.requestDownload(url)
            return .downloading
        }
        if FileManager.default.fileExists(atPath: Self.placeholderURL(for: url).path) {
            Self.requestDownload(url)
            return .downloading
        }
        return .missing
    }

    /// Runs `body` on a media file that is known to be downloaded.
    func withMedia<T>(_ name: String, _ body: (URL) -> T?) -> T? {
        (try? coordinate(reading: mediaURL(name), options: .withoutChanges) { body($0) }) ?? nil
    }

    /// Deletes media no board references that is more than 24 hours old (spec rule).
    func collectGarbage(keeping referenced: Set<String>) -> Int {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: imagesDir.path) else { return 0 }
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        var removed = 0
        for name in names where !name.hasPrefix(".") && !referenced.contains(name) {
            let url = imagesDir.appendingPathComponent(name)
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            guard let newest = [values?.creationDate, values?.contentModificationDate].compactMap({ $0 }).max(),
                  newest < cutoff else { continue }
            if (try? coordinate(writing: url, options: .forDeleting) { try FileManager.default.removeItem(at: $0) }) != nil {
                removed += 1
            }
        }
        return removed
    }
}

/// Watches the boards folder so edits made on another device show up while the app is open.
final class FolderPresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        return queue
    }()
    private let onChange: @Sendable () -> Void

    init(url: URL, onChange: @escaping @Sendable () -> Void) {
        presentedItemURL = url
        self.onChange = onChange
    }

    func presentedItemDidChange() { onChange() }
    func presentedSubitemDidChange(at url: URL) { onChange() }
    func presentedSubitemDidAppear(at url: URL) { onChange() }
    func presentedSubitem(at oldURL: URL, didMoveTo newURL: URL) { onChange() }
    func accommodatePresentedSubitemDeletion(at url: URL, completionHandler: @escaping (Error?) -> Void) {
        completionHandler(nil)
        onChange()
    }
}

// MARK: - Library

@MainActor
final class Library: ObservableObject {
    static let shared = Library()

    /// Sorted by `sort`.
    @Published private(set) var boards: [Board] = []
    /// Boards that exist in iCloud but are not downloaded yet.
    @Published private(set) var pendingBoards = 0
    @Published private(set) var loaded = false
    /// Name of the chosen folder, or nil for the on-device library.
    @Published private(set) var folderName: String?
    /// Set when a chosen folder exists in settings but could not be opened.
    @Published private(set) var folderProblem: String?
    /// Short message shown as a toast.
    @Published var notice: String?

    private(set) var files: LibraryFiles
    private var scopedURL: URL?
    private var presenter: FolderPresenter?
    private let io = DispatchQueue(label: "binterez.library.io", qos: .userInitiated)

    private var dirty = Set<String>()
    private var saveTasks: [String: Task<Void, Never>] = [:]
    private var lastWrite: [String: Date] = [:]
    private var tombstones: [String: Double] = [:]
    private var reloadTask: Task<Void, Never>?
    private var pollTask: Task<Void, Never>?
    private var draining = false
    private var collected = false
    private var publishedCache: BoardsCache?

    private static let bookmarkKey = "libraryBookmark"
    private static let currentBoardKey = "currentBoard"

    static var localRoot: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Binterez", isDirectory: true)
    }

    private init() {
        files = LibraryFiles(root: Library.localRoot)
        try? files.prepare()
        openBookmarkIfAny()
    }

    var isSynced: Bool { folderName != nil }
    var hasBookmark: Bool { UserDefaults.standard.data(forKey: Library.bookmarkKey) != nil }

    private func onIO<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            io.async { continuation.resume(with: Result { try work() }) }
        }
    }

    // MARK: Location

    /// Resolves the saved security-scoped bookmark. Falls back to the local library on failure.
    private func openBookmarkIfAny() {
        guard scopedURL == nil, let data = UserDefaults.standard.data(forKey: Library.bookmarkKey) else { return }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale),
              url.startAccessingSecurityScopedResource() else {
            folderProblem = "The chosen library folder can't be opened right now. Showing the boards on this iPhone."
            return
        }
        if stale, let fresh = try? url.bookmarkData() {
            UserDefaults.standard.set(fresh, forKey: Library.bookmarkKey)
        }
        adopt(root: url, scoped: url)
        do { try files.prepare() } catch {
            leaveFolder()
            folderProblem = "The chosen library folder can't be written to. Showing the boards on this iPhone."
        }
    }

    private func adopt(root: URL, scoped: URL?) {
        detachPresenter()
        scopedURL = scoped
        files = LibraryFiles(root: root)
        folderName = scoped.map { FileManager.default.displayName(atPath: $0.path) }
        folderProblem = nil
        boards = []
        pendingBoards = 0
        loaded = false
        dirty = []
        tombstones = [:]
        lastWrite = [:]
        saveTasks.values.forEach { $0.cancel() }
        saveTasks = [:]
        ImageCache.shared.clear()
    }

    private func leaveFolder() {
        scopedURL?.stopAccessingSecurityScopedResource()
        adopt(root: Library.localRoot, scoped: nil)
    }

    /// Whether a folder the user just picked already holds a library.
    func isLibrary(_ url: URL) -> Bool {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        return LibraryFiles(root: url).looksLikeLibrary
    }

    /// Switches the library to a folder picked with the system folder picker.
    func chooseFolder(_ url: URL) async throws {
        await flush()
        guard url.startAccessingSecurityScopedResource() else {
            throw CocoaError(.fileReadNoPermission)
        }
        do {
            let bookmark = try url.bookmarkData()
            try LibraryFiles(root: url).prepare()
            scopedURL?.stopAccessingSecurityScopedResource()
            UserDefaults.standard.set(bookmark, forKey: Library.bookmarkKey)
            adopt(root: url, scoped: url)
        } catch {
            url.stopAccessingSecurityScopedResource()
            throw error
        }
        attachPresenter()
        await reload()
    }

    /// Back to the library inside the app's own Documents folder.
    func useLocalLibrary() async {
        await flush()
        UserDefaults.standard.removeObject(forKey: Library.bookmarkKey)
        leaveFolder()
        attachPresenter()
        await reload()
    }

    /// How many boards live in the on-device library (for the "copy them over" offer).
    func localBoardCount() -> Int {
        (LibraryFiles(root: Library.localRoot).boardFileNames() ?? [])
            .filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") }.count
    }

    /// Copies on-device boards (and their media) into the current folder. Boards
    /// that already exist there are left alone. Returns how many were copied.
    func copyLocalBoards() async -> Int {
        guard isSynced else { return 0 }
        let source = LibraryFiles(root: Library.localRoot)
        let target = files
        let copied = (try? await onIO { () -> Int in
            let existing = Set((target.boardFileNames() ?? []).map { ($0 as NSString).deletingPathExtension })
            var count = 0
            for board in source.readBoards().boards where !existing.contains(board.id) {
                for name in board.referencedFiles where !target.mediaExists(name) {
                    if let data = try? source.readMedia(name) { try? target.writeMedia(data, name: name) }
                }
                if (try? target.write(board)) != nil { count += 1 }
            }
            return count
        }) ?? 0
        await reload()
        return copied
    }

    // MARK: Life cycle

    /// Call when the app becomes active.
    func activate() async {
        if scopedURL == nil, hasBookmark {
            openBookmarkIfAny()
        }
        attachPresenter()
        await reload()
        await drainInbox()
    }

    /// Call when the app goes to the background.
    func deactivate() async {
        await flush()
        detachPresenter()
        pollTask?.cancel()
        pollTask = nil
    }

    private func attachPresenter() {
        guard presenter == nil else { return }
        let presenter = FolderPresenter(url: files.boardsDir) { [weak self] in
            Task { @MainActor in self?.scheduleReload() }
        }
        NSFileCoordinator.addFilePresenter(presenter)
        self.presenter = presenter
        files.presenter = presenter
    }

    private func detachPresenter() {
        if let presenter { NSFileCoordinator.removeFilePresenter(presenter) }
        presenter = nil
        files.presenter = nil
    }

    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await self?.reload()
        }
    }

    // MARK: Loading

    func reload() async {
        let files = self.files
        let started = Date()
        guard let snapshot = try? await onIO({ files.readBoards() }), files.root == self.files.root else { return }
        merge(snapshot, started: started)
        loaded = true
        publishCache()
        if !collected, snapshot.listed, snapshot.pending.isEmpty, !isSynced {
            // Garbage collection is left to the Mac for synced folders: this device
            // may simply not have seen the board that references a file yet.
            collected = true
            let referenced = boards.reduce(into: Set<String>()) { $0.formUnion($1.referencedFiles) }
            io.async { _ = files.collectGarbage(keeping: referenced) }
        }
        if snapshot.pending.isEmpty {
            pollTask?.cancel()
            pollTask = nil
            await drainInbox()
        } else if pollTask == nil {
            // File presenters are not always told when a download finishes; look again.
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    guard !Task.isCancelled else { return }
                    await self?.reload()
                }
            }
        }
    }

    /// Last writer wins, per board, by `modified`.
    private func merge(_ snapshot: LibraryFiles.Snapshot, started: Date) {
        guard snapshot.listed else { return }
        var result: [String: Board] = Dictionary(boards.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var onDisk = snapshot.pending
        for disk in snapshot.boards {
            onDisk.insert(disk.id)
            if let deletedAt = tombstones[disk.id] {
                if disk.modified <= deletedAt {
                    let files = self.files, id = disk.id
                    io.async { try? files.deleteBoard(id) }          // our delete lost a race; redo it
                    continue
                }
                tombstones[disk.id] = nil                            // edited elsewhere after our delete
            }
            if let memory = result[disk.id], memory.modified >= disk.modified { continue }
            result[disk.id] = disk
            dirty.remove(disk.id)
            saveTasks[disk.id]?.cancel()
        }
        for id in result.keys where !onDisk.contains(id) {
            let writtenSince = lastWrite[id].map { $0 >= started } ?? false
            if !dirty.contains(id) && !writtenSince { result[id] = nil }   // deleted on another device
        }
        let sorted = result.values.sorted { ($0.sort, $0.name, $0.id) < ($1.sort, $1.name, $1.id) }
        if sorted != boards { boards = sorted }
        if pendingBoards != snapshot.pending.subtracting(result.keys).count {
            pendingBoards = snapshot.pending.subtracting(result.keys).count
        }
    }

    // MARK: Editing

    func board(_ id: String) -> Board? { boards.first { $0.id == id } }

    /// Applies a change to a board, stamps `modified` and schedules the write.
    func update(_ id: String, _ change: (inout Board) -> Void) {
        guard let index = boards.firstIndex(where: { $0.id == id }) else { return }
        var board = boards[index]
        change(&board)
        guard board != boards[index] else { return }
        board.modified = max(Date().timeIntervalSince1970, boards[index].modified + 0.001)
        var all = boards
        all[index] = board
        boards = all.sorted { ($0.sort, $0.name, $0.id) < ($1.sort, $1.name, $1.id) }
        scheduleSave(id)
        publishCache()
    }

    @discardableResult
    func createBoard(named name: String) -> Board {
        let board = Board(name: name, sort: (boards.map(\.sort).max() ?? 0) + 1)
        boards.append(board)
        scheduleSave(board.id, delay: 0)
        publishCache()
        return board
    }

    func deleteBoard(_ id: String) {
        guard boards.contains(where: { $0.id == id }) else { return }
        boards.removeAll { $0.id == id }
        tombstones[id] = Date().timeIntervalSince1970
        dirty.remove(id)
        saveTasks[id]?.cancel()
        let files = self.files
        io.async { try? files.deleteBoard(id) }     // media is left for garbage collection
        publishCache()
    }

    /// Reorders by giving each moved board a `sort` between its new neighbours,
    /// so only the moved board's file is rewritten.
    func moveBoards(from source: IndexSet, to destination: Int) {
        var order = boards
        order.move(fromOffsets: source, toOffset: destination)
        let movedIDs = Set(source.map { boards[$0].id })
        for index in order.indices where movedIDs.contains(order[index].id) {
            let before = index > 0 ? order[index - 1].sort : nil
            let after = order[(index + 1)...].first { !movedIDs.contains($0.id) }?.sort
            let sort: Double
            switch (before, after) {
            case let (b?, a?) where a > b: sort = (a + b) / 2
            case let (b?, _): sort = b + 1
            case let (nil, a?): sort = a - 1
            default: sort = 1
            }
            order[index].sort = sort
            let id = order[index].id
            update(id) { $0.sort = sort }
        }
    }

    /// Writes image data into images/ and drops it on a board with masonry placement.
    @discardableResult
    func addImage(_ data: Data, source: String?, to boardID: String) async -> String? {
        guard let info = ImageInfo(data: data) else { return nil }
        let itemID = UUID().uuidString
        let name = "\(itemID).\(info.ext)"
        let files = self.files
        do {
            try await onIO { try files.writeMedia(data, name: name) }
        } catch {
            notice = "Couldn't save the image: \(error.localizedDescription)"
            return nil
        }
        guard board(boardID) != nil else { return nil }
        update(boardID) { board in
            var item = Item.image(file: name, pixelSize: info.pixelSize, source: source)
            item.id = itemID
            Masonry.place(&item, in: board.items, gap: board.effectiveGap)
            board.items.append(item)
        }
        return itemID
    }

    // MARK: Saving

    private func scheduleSave(_ id: String, delay: UInt64 = 400_000_000) {
        dirty.insert(id)
        saveTasks[id]?.cancel()
        saveTasks[id] = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard !Task.isCancelled else { return }
            await self?.save(id)
        }
    }

    private func save(_ id: String) async {
        guard dirty.contains(id), let board = board(id) else { return }
        dirty.remove(id)
        lastWrite[id] = Date()
        let files = self.files
        do {
            try await onIO { try files.write(board) }
            lastWrite[id] = Date()
        } catch {
            if files.root == self.files.root { dirty.insert(id) }
            notice = "Couldn't save “\(board.name)”: \(error.localizedDescription)"
        }
    }

    /// Writes everything that is waiting. Call before leaving the foreground.
    func flush() async {
        saveTasks.values.forEach { $0.cancel() }
        saveTasks = [:]
        for id in dirty { await save(id) }
    }

    // MARK: Per-device state and the share extension

    /// Which board is "current" is per-device state, never stored in the library.
    var currentBoardID: String? {
        get { UserDefaults.standard.string(forKey: Library.currentBoardKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Library.currentBoardKey)
            publishCache()
        }
    }

    /// Tells the share extension which boards exist.
    private func publishCache() {
        let current = currentBoardID.flatMap { id in boards.contains { $0.id == id } ? id : nil } ?? boards.first?.id
        let cache = BoardsCache(boards: boards.map { BoardRef(id: $0.id, name: $0.name) }, current: current)
        guard cache != publishedCache else { return }
        publishedCache = cache
        DispatchQueue.global(qos: .utility).async { cache.save() }
    }

    /// Moves everything the share extension left in the App Group Inbox onto boards.
    func drainInbox() async {
        guard loaded, !draining, let inbox = AppGroup.inbox() else { return }
        let entries = Inbox.pending(in: inbox)
        guard !entries.isEmpty else { return }
        // An empty list may just mean iCloud has not delivered the boards yet.
        if boards.isEmpty && pendingBoards > 0 { return }
        draining = true
        defer { draining = false }

        var counts: [String: Int] = [:]
        for entry in entries {
            let target: String
            if let wanted = entry.board, board(wanted) != nil {
                target = wanted
            } else if let current = currentBoardID, board(current) != nil {
                target = current
            } else if let first = boards.first {
                target = first.id
            } else {
                target = createBoard(named: "Moodboard").id
            }
            let url = inbox.appendingPathComponent(entry.file)
            if let data = try? Data(contentsOf: url, options: .mappedIfSafe) {
                if await addImage(data, source: entry.source, to: target) != nil {
                    counts[target, default: 0] += 1
                } else if ImageInfo(data: data) != nil {
                    continue                    // a real image we failed to store: keep it for next time
                }
            }
            Inbox.remove(entry, in: inbox)
        }
        let total = counts.values.reduce(0, +)
        guard total > 0 else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        if counts.count == 1, let name = board(counts.keys.first!)?.name {
            notice = total == 1 ? "Slapped to \(name)" : "Slapped \(total) images to \(name)"
        } else {
            notice = "Slapped \(total) images"
        }
    }
}

// MARK: - Image cache

/// Downsampled images, decoded off the main thread with ImageIO. The canvas asks
/// for a pixel size that matches what is on screen, so a board with a few hundred
/// images stays small in memory until the user zooms in.
final class ImageCache: @unchecked Sendable {
    static let shared = ImageCache()

    enum Outcome {
        case image(UIImage)
        case downloading
        case missing
    }

    static let buckets = [128, 256, 512, 1024, 2048]

    /// Smallest standard size that covers `pixels`.
    static func bucket(for pixels: CGFloat) -> Int {
        buckets.first { CGFloat($0) >= pixels } ?? buckets[buckets.count - 1]
    }

    private let cache = NSCache<NSString, UIImage>()
    private let queue: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
        return queue
    }()

    private init() {
        cache.totalCostLimit = 220 * 1024 * 1024
    }

    func clear() { cache.removeAllObjects() }

    private func key(_ name: String, _ maxPixel: Int) -> NSString { "\(name)@\(maxPixel)" as NSString }

    func cached(_ name: String, maxPixel: Int) -> UIImage? { cache.object(forKey: key(name, maxPixel)) }

    func load(_ name: String, files: LibraryFiles, maxPixel: Int) async -> Outcome {
        if let hit = cached(name, maxPixel: maxPixel) { return .image(hit) }
        return await withCheckedContinuation { continuation in
            queue.addOperation { [self] in
                switch files.mediaState(name) {
                case .missing: continuation.resume(returning: .missing)
                case .downloading, .loading: continuation.resume(returning: .downloading)
                case .ready:
                    if let image = files.withMedia(name, { Self.decode($0, maxPixel: maxPixel) }) {
                        let cost = (image.cgImage?.bytesPerRow ?? 0) * (image.cgImage?.height ?? 0)
                        cache.setObject(image, forKey: key(name, maxPixel), cost: cost)
                        continuation.resume(returning: .image(image))
                    } else {
                        continuation.resume(returning: .missing)
                    }
                }
            }
        }
    }

    private static let videoExtensions: Set<String> = ["mp4", "mov", "m4v"]

    private static func decode(_ url: URL, maxPixel: Int) -> UIImage? {
        if videoExtensions.contains(url.pathExtension.lowercased()) {
            // A video without a poster: use its first frame.
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
            return (try? generator.copyCGImage(at: .zero, actualTime: nil)).map { UIImage(cgImage: $0) }
        }
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,      // bake in EXIF orientation
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        // Index 0: an animated GIF shows its first frame.
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}

/// Loads one media file for display and keeps retrying while it is still
/// arriving from iCloud. The closure gets the image (if any) and the state.
struct MediaLoader<Content: View>: View {
    let name: String?
    let files: LibraryFiles
    let maxPixel: Int
    @ViewBuilder var content: (UIImage?, MediaState) -> Content

    @State private var image: UIImage?
    @State private var state = MediaState.loading
    @State private var shownName: String?

    var body: some View {
        content(shownName == name ? image : nil, state)
            .task(id: "\(files.root.path)|\(name ?? "")|\(maxPixel)") { await load() }
    }

    private func load() async {
        guard let name, !name.isEmpty else {
            image = nil
            state = .missing
            return
        }
        if shownName != name {
            image = nil
            state = .loading
            shownName = name
        }
        while !Task.isCancelled {
            switch await ImageCache.shared.load(name, files: files, maxPixel: maxPixel) {
            case .image(let loaded):
                image = loaded
                state = .ready
                return
            case .downloading:
                if image == nil { state = .downloading }
            case .missing:
                if image == nil { state = .missing }
            }
            // Not here yet: the file may still be on its way from another device.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
        }
    }
}

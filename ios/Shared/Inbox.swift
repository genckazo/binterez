// The hand-off between the share extension and the app, inside the shared App
// Group container:
//
//   <group>/Inbox/<UUID>.<ext>    the slapped media file
//   <group>/Inbox/<UUID>.json     sidecar, written last (its presence = "ready")
//   <group>/boards.json           board names, cached by the app for the chooser
//
// The extension only ever writes here. The app drains the Inbox into the library.
import Foundation

enum AppGroup {
    /// Comes from the APP_GROUP_ID build setting (see Config/*.plist), so a
    /// renamed group only has to be changed in the project's build settings.
    static let id: String = (Bundle.main.object(forInfoDictionaryKey: "BinterezAppGroup") as? String)
        .flatMap { $0.isEmpty ? nil : $0 } ?? "group.local.binterez"

    /// nil when the build has no App Group entitlement (for example an unsigned build).
    static var container: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
    }

    static var boardsCacheURL: URL? { container?.appendingPathComponent("boards.json") }

    /// The Inbox folder, created on demand. nil when the container is missing or read-only.
    static func inbox() -> URL? {
        guard let dir = container?.appendingPathComponent("Inbox", isDirectory: true) else { return nil }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            return nil
        }
    }
}

struct BoardRef: Codable, Equatable, Identifiable {
    var id: String
    var name: String
}

/// What the app tells the extension about the library.
struct BoardsCache: Codable, Equatable {
    var boards: [BoardRef] = []
    /// The board new slaps go to when the user does not choose one.
    var current: String?

    static func load() -> BoardsCache {
        guard let url = AppGroup.boardsCacheURL, let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(BoardsCache.self, from: data) else { return BoardsCache() }
        return cache
    }

    func save() {
        guard let url = AppGroup.boardsCacheURL, let data = try? JSONEncoder().encode(self) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

/// The JSON sidecar next to each media file in the Inbox.
struct InboxEntry: Codable, Equatable {
    var file: String
    var source: String?
    var date: Double
    var board: String?
}

enum Inbox {
    /// Stores one slapped image. `data` is written as-is; nothing is decoded.
    @discardableResult
    static func add(_ data: Data, ext: String, source: String?, board: String?, in dir: URL) throws -> InboxEntry {
        let name = UUID().uuidString
        let entry = InboxEntry(file: "\(name).\(ext)", source: source,
                               date: Date().timeIntervalSince1970, board: board)
        try data.write(to: dir.appendingPathComponent(entry.file), options: .atomic)
        try write(entry, in: dir)
        return entry
    }

    /// Same, for a file already on disk (moved, so the bytes never pass through memory).
    @discardableResult
    static func add(fileAt url: URL, ext: String, source: String?, board: String?, in dir: URL) throws -> InboxEntry {
        let name = UUID().uuidString
        let entry = InboxEntry(file: "\(name).\(ext)", source: source,
                               date: Date().timeIntervalSince1970, board: board)
        let target = dir.appendingPathComponent(entry.file)
        do { try FileManager.default.moveItem(at: url, to: target) } catch {
            try FileManager.default.copyItem(at: url, to: target)
        }
        try write(entry, in: dir)
        return entry
    }

    static func write(_ entry: InboxEntry, in dir: URL) throws {
        let sidecar = dir.appendingPathComponent(entry.file).deletingPathExtension().appendingPathExtension("json")
        try JSONEncoder().encode(entry).write(to: sidecar, options: .atomic)
    }

    /// Entries that are ready (sidecar present), oldest first.
    static func pending(in dir: URL) -> [InboxEntry] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasSuffix(".json") }
            .compactMap { try? JSONDecoder().decode(InboxEntry.self, from: Data(contentsOf: dir.appendingPathComponent($0))) }
            .sorted { $0.date < $1.date }
    }

    static func remove(_ entry: InboxEntry, in dir: URL) {
        let media = dir.appendingPathComponent(entry.file)
        try? FileManager.default.removeItem(at: media.deletingPathExtension().appendingPathExtension("json"))
        try? FileManager.default.removeItem(at: media)
    }
}

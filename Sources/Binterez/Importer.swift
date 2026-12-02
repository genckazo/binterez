import AppKit

enum ImportError: LocalizedError {
    case notAnImage, badURL, noBoard
    var errorDescription: String? {
        switch self {
        case .noBoard: return "That board no longer exists"
        case .notAnImage: return "That link didn't return an image"
        case .badURL: return "Not a web image link"
        }
    }
}

enum Importer {
    /// Pinterest serves thumbnails like /236x/ab/cd/ef/x.jpg; the same path under
    /// /originals/ (or /736x/) is the full-size file. Try the biggest first.
    static func candidates(for url: URL) -> [URL] {
        guard url.host?.hasSuffix("pinimg.com") == true else { return [url] }
        var parts = url.path.split(separator: "/").map(String.init)
        guard let first = parts.first,
              first.range(of: #"^\d+x\d*(_RS)?$"#, options: .regularExpression) != nil else { return [url] }
        var result: [URL] = []
        for size in ["originals", "736x"] where size != first {
            parts[0] = size
            var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
            comps?.path = "/" + parts.joined(separator: "/")
            if let candidate = comps?.url { result.append(candidate) }
        }
        result.append(url)
        return result
    }

    static func download(_ url: URL, video: Bool = false) async throws -> Data {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
            throw ImportError.badURL
        }
        var lastError: Error = ImportError.notAnImage
        for candidate in video ? [url] : candidates(for: url) {
            var request = URLRequest(url: candidate, timeoutInterval: video ? 18 : 10)
            request.setValue(
                "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
                forHTTPHeaderField: "User-Agent")
            if candidate.host?.hasSuffix("pinimg.com") == true {
                request.setValue("https://www.pinterest.com/", forHTTPHeaderField: "Referer")
            }
            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { continue }
                if video {
                    // MP4/MOV files carry "ftyp" at byte 4.
                    guard data.count > 12, data.count < 250_000_000,
                          String(data: data[4..<8], encoding: .ascii) == "ftyp" else { continue }
                } else {
                    guard data.count < 60_000_000, NSBitmapImageRep(data: data) != nil else { continue }
                }
                return data
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Download and drop onto the current board. Returns the board name.
    @MainActor
    static func slap(url: URL, page: String?, title: String? = nil, center: CGPoint? = nil, board: UUID? = nil,
                     video: URL? = nil) async throws -> String {
        let store = Store.shared
        guard let target = store.board(board) else { throw ImportError.noBoard }
        let data = try await download(url)
        var clip: Data?
        if let video { clip = try? await download(video, video: true) }
        let suppliedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let pinTitle = suppliedTitle?.isEmpty == false ? suppliedTitle : url.deletingPathExtension().lastPathComponent
        guard store.addImage(data: data, source: page ?? url.absoluteString, title: pinTitle, center: center,
                             board: target.id, video: clip) != nil else {
            throw ImportError.notAnImage
        }
        Sound.slap()
        return target.name
    }

    /// Let the user drag a box anywhere on screen and slap what's inside it.
    @MainActor
    static func slapScreenshot() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("binterez-\(UUID().uuidString).png")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-x", file.path]
        process.terminationHandler = { _ in
            Task { @MainActor in
                defer { try? FileManager.default.removeItem(at: file) }
                guard let data = try? Data(contentsOf: file) else { return } // cancelled with Esc
                if Store.shared.addImage(data: data, source: nil) != nil { Sound.slap() }
            }
        }
        try? process.run()
    }

    /// Take whatever image is on a pasteboard (files, a dragged web image, raw image data, or a link).
    @MainActor
    @discardableResult
    static func importPasteboard(_ pb: NSPasteboard, center: CGPoint? = nil) -> Bool {
        let store = Store.shared

        if let urls = pb.readObjects(forClasses: [NSURL.self],
                                     options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            var added = false
            for (index, url) in urls.enumerated() {
                if url.pathExtension == "binterez" {
                    if BoardFile.importBoard(from: url) { added = true }
                    continue
                }
                guard let data = try? Data(contentsOf: url) else { continue }
                let spot = center.map { CGPoint(x: $0.x + Double(index) * 24, y: $0.y + Double(index) * 24) }
                if store.addImage(data: data, source: nil, title: url.deletingPathExtension().lastPathComponent,
                                  center: spot) != nil { added = true }
            }
            if added { Sound.slap(); return true }
        }

        let fallback = imageData(from: pb)
        let page = pb.string(forType: .URL) ?? pb.string(forType: .string)

        // A web image dragged from a browser: prefer its link so we can fetch full size.
        if let remote = imageURL(from: pb) {
            Task { @MainActor in
                do {
                    _ = try await slap(url: remote, page: page, center: center)
                } catch {
                    if let fallback, store.addImage(data: fallback, source: page, center: center) != nil {
                        Sound.slap()
                    } else {
                        NSSound.beep()
                    }
                }
            }
            return true
        }
        let source = page.flatMap(StoreIngest.webURL)?.absoluteString
        if let fallback, store.addImage(data: fallback, source: source, center: center) != nil {
            Sound.slap()
            return true
        }
        return false
    }

    private static func imageData(from pb: NSPasteboard) -> Data? {
        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pb.data(forType: type) { return data }
        }
        return nil
    }

    private static func imageURL(from pb: NSPasteboard) -> URL? {
        if let html = pb.string(forType: .html),
           let match = html.range(of: #"<img[^>]+src=["']([^"']+)["']"#, options: [.regularExpression, .caseInsensitive]) {
            let tag = String(html[match])
            if let src = tag.range(of: #"src=["']([^"']+)["']"#, options: [.regularExpression, .caseInsensitive]) {
                let raw = tag[src].dropFirst(5).dropLast()
                let cleaned = raw.replacingOccurrences(of: "&amp;", with: "&")
                if let url = URL(string: cleaned), url.scheme?.hasPrefix("http") == true { return url }
            }
        }
        if let text = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: text), url.scheme?.hasPrefix("http") == true,
           url.host?.hasSuffix("pinimg.com") == true
            || ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic"].contains(url.pathExtension.lowercased()) {
            return url
        }
        return nil
    }
}

enum Sound {
    private static var last = Date.distantPast

    /// A soft pop when something lands. Off in Settings; rate-limited so bulk slaps don't rattle.
    static func slap() {
        guard UserDefaults.standard.object(forKey: "slapSound") as? Bool ?? true,
              Date().timeIntervalSince(last) > 0.12 else { return }
        last = Date()
        NSSound(named: "Pop")?.play()
    }
}

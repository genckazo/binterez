// Downloading images from the web: Pinterest thumbnail upgrading (same rules as
// Importer.candidates in the Mac app) and finding the main image of a web page.
// Used by the app ("Add from link", Paste) and by the share extension.
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImportError: LocalizedError {
    case notAnImage, badURL, noImageOnPage

    var errorDescription: String? {
        switch self {
        case .notAnImage: return "That link didn't return an image"
        case .badURL: return "Not a web link"
        case .noImageOnPage: return "Couldn't find an image on that page"
        }
    }
}

/// What ImageIO says about a blob of image data, without decoding the pixels.
struct ImageInfo {
    var ext: String
    var pixelSize: CGSize

    init?(source: CGImageSource) {
        guard CGImageSourceGetCount(source) > 0,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let h = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              w > 0, h > 0 else { return nil }
        let orientation = (props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        pixelSize = orientation >= 5 ? CGSize(width: h, height: w) : CGSize(width: w, height: h)
        ext = (CGImageSourceGetType(source) as String?)
            .flatMap { UTType($0)?.preferredFilenameExtension } ?? "png"
        if ext == "jpeg" { ext = "jpg" }
    }

    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        self.init(source: source)
    }

    init?(url: URL) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        self.init(source: source)
    }
}

enum Importer {
    static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15"
    static let maxBytes = 60_000_000
    static let imageExtensions: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "avif", "heic"]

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

    static func isWebURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased() else { return false }
        return (scheme == "https" || scheme == "http") && url.host != nil
    }

    /// True when the URL itself points at an image file rather than a page.
    static func looksLikeImage(_ url: URL) -> Bool {
        url.host?.hasSuffix("pinimg.com") == true || imageExtensions.contains(url.pathExtension.lowercased())
    }

    private static func request(_ url: URL) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        if url.host?.hasSuffix("pinimg.com") == true {
            request.setValue("https://www.pinterest.com/", forHTTPHeaderField: "Referer")
        }
        return request
    }

    /// Downloads an image, trying the larger Pinterest variants first.
    static func download(_ url: URL) async throws -> Data {
        guard isWebURL(url) else { throw ImportError.badURL }
        var lastError: Error = ImportError.notAnImage
        for candidate in candidates(for: url) {
            do {
                let (data, response) = try await URLSession.shared.data(for: request(candidate))
                guard (response as? HTTPURLResponse)?.statusCode == 200,
                      data.count < maxBytes, ImageInfo(data: data) != nil else { continue }
                return data
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    /// Takes whatever link the user shared or pasted. An image link is downloaded
    /// directly; a page link (for example https://pin.it/xxxx) is fetched following
    /// redirects and its main image (og:image, then twitter:image) is downloaded.
    /// Returns the image and the page URL to remember as `source`.
    static func resolve(_ url: URL) async throws -> (data: Data, source: String) {
        guard isWebURL(url) else { throw ImportError.badURL }
        if looksLikeImage(url), let data = try? await download(url) {
            return (data, url.absoluteString)
        }
        let (body, response) = try await URLSession.shared.data(for: request(url))
        let finalURL = response.url ?? url
        if body.count < maxBytes, ImageInfo(data: body) != nil {
            return (body, url.absoluteString)
        }
        let html = String(decoding: body.prefix(3_000_000), as: UTF8.self)
        guard let image = PageImage.find(in: html, base: finalURL) else { throw ImportError.noImageOnPage }
        return (try await download(image), cleanSource(finalURL))
    }

    /// The page URL worth remembering: Pinterest's share redirects add tracking queries.
    static func cleanSource(_ url: URL) -> String {
        guard let host = url.host, host.contains("pinterest."),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url.absoluteString }
        comps.query = nil
        comps.fragment = nil
        return comps.url?.absoluteString ?? url.absoluteString
    }

    /// First web link inside a piece of shared text.
    static func firstLink(in text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.contains(" "), let url = URL(string: trimmed), isWebURL(url) { return url }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(trimmed.startIndex..., in: trimmed)
        return detector?.matches(in: trimmed, range: range).compactMap(\.url).first(where: isWebURL)
    }
}

/// Finds the main image of an HTML page from its meta tags.
enum PageImage {
    private static let preference = [
        "og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src",
    ]

    static func find(in html: String, base: URL) -> URL? {
        var found: [String: String] = [:]
        for tag in matches(#"<(?:meta|link)\b[^>]*>"#, in: html) {
            let attrs = attributes(of: tag)
            if tag.lowercased().hasPrefix("<meta") {
                guard let key = (attrs["property"] ?? attrs["name"])?.lowercased(),
                      let content = attrs["content"], !content.isEmpty, found[key] == nil else { continue }
                found[key] = content
            } else if attrs["rel"]?.lowercased() == "image_src", let href = attrs["href"], found["image_src"] == nil {
                found["image_src"] = href
            }
        }
        for key in preference + ["image_src"] {
            if let raw = found[key], let url = URL(string: decodeEntities(raw), relativeTo: base)?.absoluteURL,
               Importer.isWebURL(url), url.host != "s.pinimg.com" {     // Pinterest's generic share logo
                return url
            }
        }
        return nil
    }

    private static func matches(_ pattern: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
        else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range) }
    }

    private static func attributes(of tag: String) -> [String: String] {
        guard let regex = try? NSRegularExpression(
            pattern: #"([a-zA-Z_:][-a-zA-Z0-9_:.]*)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'>]+))"#) else { return [:] }
        let ns = tag as NSString
        var out: [String: String] = [:]
        for m in regex.matches(in: tag, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1)).lowercased()
            for group in 2...4 where m.range(at: group).location != NSNotFound {
                if out[name] == nil { out[name] = ns.substring(with: m.range(at: group)) }
            }
        }
        return out
    }

    static func decodeEntities(_ s: String) -> String {
        var out = s
        for (entity, char) in [("&amp;", "&"), ("&quot;", "\""), ("&#x27;", "'"), ("&#39;", "'"),
                               ("&#x2F;", "/"), ("&#47;", "/"), ("&lt;", "<"), ("&gt;", ">")] {
            out = out.replacingOccurrences(of: entity, with: char, options: .caseInsensitive)
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

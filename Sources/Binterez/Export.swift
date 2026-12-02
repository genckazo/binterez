import AppKit
import UniformTypeIdentifiers

struct ExportOptions {
    enum Format: String, CaseIterable, Identifiable {
        case png = "PNG", jpg = "JPEG", pdf = "PDF"
        var id: String { rawValue }
        var type: UTType { self == .png ? .png : self == .jpg ? .jpeg : .pdf }
    }

    enum Size: String, CaseIterable, Identifiable {
        case content = "Fit the board"
        case wide = "16:9 — 1920 × 1080"
        case square = "Square — 2000 × 2000"
        case story = "9:16 — 1080 × 1920"
        case a4Portrait = "A4 portrait"
        case a4Landscape = "A4 landscape"
        var id: String { rawValue }

        var pixels: CGSize? {
            switch self {
            case .content: return nil
            case .wide: return CGSize(width: 1920, height: 1080)
            case .square: return CGSize(width: 2000, height: 2000)
            case .story: return CGSize(width: 1080, height: 1920)
            case .a4Portrait: return CGSize(width: 2480, height: 3508)
            case .a4Landscape: return CGSize(width: 3508, height: 2480)
            }
        }
    }

    var format = Format.png
    var size = Size.content
    var transparent = false
}

@MainActor
enum Exporter {
    static func data(board: Board, options: ExportOptions, fallbackBackground: NSColor) -> Data? {
        guard let box = board.contentBounds?.insetBy(dx: -40, dy: -40) else { return nil }
        let background = NSColor(hex: board.background) ?? fallbackBackground
        var canvas = options.size.pixels ?? {
            let factor = min(2, 8000 / max(box.width, box.height))
            return CGSize(width: (box.width * factor).rounded(), height: (box.height * factor).rounded())
        }()

        if options.format == .pdf {
            if options.size == .a4Portrait { canvas = CGSize(width: 595, height: 842) }
            if options.size == .a4Landscape { canvas = CGSize(width: 842, height: 595) }
            let output = NSMutableData()
            var mediaBox = CGRect(origin: .zero, size: canvas)
            guard let consumer = CGDataConsumer(data: output),
                  let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else { return nil }
            context.beginPDFPage(nil)
            draw(board, in: context, canvas: canvas, box: box, background: options.transparent ? nil : background, ink: background.readableText)
            context.endPDFPage()
            context.closePDF()
            return output as Data
        }

        let opaque = options.format == .jpg || !options.transparent
        let alpha: CGImageAlphaInfo = options.format == .jpg ? .noneSkipLast : .premultipliedLast
        guard let context = CGContext(data: nil, width: Int(canvas.width), height: Int(canvas.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue) else { return nil }
        draw(board, in: context, canvas: canvas, box: box, background: opaque ? background : nil, ink: background.readableText)
        guard let image = context.makeImage() else { return nil }
        let rep = NSBitmapImageRep(cgImage: image)
        return options.format == .jpg
            ? rep.representation(using: .jpeg, properties: [.compressionFactor: 0.92])
            : rep.representation(using: .png, properties: [:])
    }

    /// Draws the board with full-resolution images. Coordinates inside are board points, y down.
    private static func draw(_ board: Board, in context: CGContext, canvas: CGSize, box: CGRect, background: NSColor?, ink: NSColor) {
        let store = Store.shared
        if let background {
            context.setFillColor(background.cgColor)
            context.fill(CGRect(origin: .zero, size: canvas))
        }
        let scale = min(canvas.width / box.width, canvas.height / box.height)
        context.translateBy(x: 0, y: canvas.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: (canvas.width - box.width * scale) / 2, y: (canvas.height - box.height * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        context.translateBy(x: -box.minX, y: -box.minY)
        context.interpolationQuality = .high

        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        defer { NSGraphicsContext.current = previous }

        func text(_ string: String, font: NSFont, color: NSColor, in rect: CGRect, centered: Bool = false) {
            let style = NSMutableParagraphStyle()
            style.alignment = centered ? .center : .left
            (string as NSString).draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading],
                                      attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        }

        for item in board.items {
            context.saveGState()
            context.translateBy(x: item.rect.midX, y: item.rect.midY)
            context.rotate(by: item.angle * .pi / 180)
            let rect = CGRect(x: -item.w / 2, y: -item.h / 2, width: item.w, height: item.h)

            switch item.type {
            case .image, .video:
                guard let file = item.type == .video ? item.poster : item.file,
                      var image = ImageCache.load(store.url(for: file), maxPixels: 4000) else { break }
                if let crop = item.crop {
                    let pixels = CGRect(x: crop.x * Double(image.width), y: crop.y * Double(image.height),
                                        width: crop.w * Double(image.width), height: crop.h * Double(image.height))
                    image = image.cropping(to: pixels) ?? image
                }
                context.addPath(CGPath(roundedRect: rect, cornerWidth: min(board.radius, item.w / 2),
                                       cornerHeight: min(board.radius, item.h / 2), transform: nil))
                context.clip()
                context.scaleBy(x: item.flipH == true ? -1 : 1, y: item.flipV == true ? 1 : -1)
                context.draw(image, in: rect)

            case .note:
                if let fill = NSColor(hex: item.color) {
                    context.setFillColor(fill.cgColor)
                    context.addPath(CGPath(roundedRect: rect, cornerWidth: 4, cornerHeight: 4, transform: nil))
                    context.fillPath()
                }
                let pad = ItemLayer.notePadding(item)
                text(item.text ?? "", font: ItemLayer.noteFont(item),
                     color: NSColor(hex: item.color)?.readableText ?? ink, in: rect.insetBy(dx: pad, dy: pad))

            case .swatch:
                let chip = CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: max(1, rect.height - 22))
                context.setFillColor((NSColor(hex: item.color) ?? .gray).cgColor)
                context.addPath(CGPath(roundedRect: chip, cornerWidth: 8, cornerHeight: 8, transform: nil))
                context.fillPath()
                text(item.color ?? "", font: .monospacedSystemFont(ofSize: min(11, rect.width / 6.2), weight: .medium),
                     color: ink.withAlphaComponent(0.75),
                     in: CGRect(x: rect.minX, y: rect.maxY - 18, width: rect.width, height: 16), centered: true)

            case .frame:
                let base = NSColor(hex: item.color) ?? ink
                let path = CGPath(roundedRect: rect, cornerWidth: 14, cornerHeight: 14, transform: nil)
                context.setFillColor(base.withAlphaComponent(0.06).cgColor)
                context.addPath(path)
                context.fillPath()
                context.setStrokeColor(base.withAlphaComponent(0.3).cgColor)
                context.setLineWidth(1.5)
                context.addPath(path)
                context.strokePath()
                text(item.text ?? "", font: .systemFont(ofSize: 14, weight: .semibold), color: base.withAlphaComponent(0.8),
                     in: CGRect(x: rect.minX + 6, y: rect.minY - 24, width: max(40, rect.width - 12), height: 20))
            }
            context.restoreGState()
        }
    }

    static func save(options: ExportOptions) {
        let store = Store.shared
        let fallback = CanvasView.current?.boardColor ?? CanvasView.defaultBackground(dark: false)
        guard let data = data(board: store.current, options: options, fallbackBackground: fallback) else { return NSSound.beep() }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [options.format.type]
        panel.nameFieldStringValue = store.current.name
        guard panel.runModal() == .OK, let url = panel.url else { return }
        try? data.write(to: url)
    }

    static func copyToClipboard() {
        let fallback = CanvasView.current?.boardColor ?? CanvasView.defaultBackground(dark: false)
        guard let data = data(board: Store.shared.current, options: ExportOptions(), fallbackBackground: fallback),
              let image = NSImage(data: data) else { return NSSound.beep() }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }
}

/// A board packed into one `.binterez` file (a zip of its JSON and pictures) to send to someone.
@MainActor
enum BoardFile {
    private static func ditto(_ arguments: [String]) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = arguments
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    static func share() {
        let store = Store.shared
        let board = store.current
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "binterez") ?? .zip]
        panel.nameFieldStringValue = "\(board.name).binterez"
        guard panel.runModal() == .OK, let destination = panel.url else { return }

        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("binterez-\(UUID().uuidString)")
        let images = stage.appendingPathComponent("images")
        try? fm.createDirectory(at: images, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stage) }
        guard let json = try? JSONEncoder().encode(board),
              (try? json.write(to: stage.appendingPathComponent("board.json"))) != nil else { return NSSound.beep() }
        for item in board.items {
            for file in [item.file, item.poster].compactMap({ $0 }) {
                try? fm.copyItem(at: store.url(for: file), to: images.appendingPathComponent(file))
            }
        }
        try? fm.removeItem(at: destination)
        if !ditto(["-c", "-k", "--norsrc", "--noextattr", stage.path, destination.path]) { NSSound.beep() }
    }

    static func pickAndImport() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "binterez") ?? .zip, .zip]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if !importBoard(from: url) { NSSound.beep() }
    }

    @discardableResult
    static func importBoard(from url: URL) -> Bool {
        let store = Store.shared
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("binterez-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stage) }
        guard ditto(["-x", "-k", url.path, stage.path]),
              let data = try? Data(contentsOf: stage.appendingPathComponent("board.json")),
              var board = try? JSONDecoder().decode(Board.self, from: data) else { return false }
        for index in board.items.indices {
            // Only plain file names are allowed in; anything with a path in it is dropped.
            for keyPath in [\Item.file, \Item.poster] {
                guard let name = board.items[index][keyPath: keyPath] else { continue }
                guard name == (name as NSString).lastPathComponent, !name.hasPrefix(".") else {
                    board.items[index][keyPath: keyPath] = nil
                    continue
                }
                let target = store.url(for: name)
                if !fm.fileExists(atPath: target.path) {
                    try? fm.copyItem(at: stage.appendingPathComponent("images").appendingPathComponent(name), to: target)
                }
            }
        }
        board.id = UUID()
        board.storeEnabled = nil
        board.items = board.items.map { var copy = $0; copy.id = UUID(); return copy }
        store.addBoard(board)
        return true
    }
}

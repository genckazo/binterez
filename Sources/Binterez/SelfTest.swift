import AppKit

/// Developer check, run with BINTEREZ_SELFTEST=<output folder>. It drives the same code paths as the
/// menus (notes, sections, crop, rotate, flip, palette, undo, export) and writes a report and exports.
enum SelfTest {
    static func runIfRequested() {
        guard let folder = ProcessInfo.processInfo.environment["BINTEREZ_SELFTEST"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { MainActor.assumeIsolated { run(URL(fileURLWithPath: folder)) } }
    }

    @MainActor
    private static func run(_ out: URL) {
        let store = Store.shared
        var report: [String] = []
        func check(_ name: String, _ pass: Bool) { report.append("\(pass ? "PASS" : "FAIL")  \(name)") }
        try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let images = store.current.items.filter { $0.type == .image }
        check("board has images to work with", images.count >= 4)
        guard images.count >= 4 else { return finish(report, out) }
        let count = store.current.items.count

        store.edit { board in
            let i = board.items.firstIndex { $0.id == images[0].id }!
            board.items[i].rotation = 12
            let j = board.items.firstIndex { $0.id == images[1].id }!
            board.items[j].flipH = true
            let k = board.items.firstIndex { $0.id == images[2].id }!
            let old = board.items[k]
            board.items[k].crop = Crop(x: 0.25, y: 0.25, w: 0.5, h: 0.5)
            board.items[k].w = old.w * 0.5
            board.items[k].h = old.h * 0.5
        }
        check("edit applied", store.current.items.first { $0.id == images[0].id }?.rotation == 12)
        store.undo()
        check("undo restores", store.current.items.first { $0.id == images[0].id }?.rotation == nil)
        store.redo()
        check("redo reapplies", store.current.items.first { $0.id == images[2].id }?.crop != nil)

        let box = store.current.contentBounds ?? .zero
        _ = store.addNote(sticky: true, center: CGPoint(x: box.maxX + 160, y: box.minY + 60))
        _ = store.addNote(sticky: false, center: CGPoint(x: box.maxX + 160, y: box.minY + 160))
        _ = store.addFrame(around: images[3].bounds, center: nil)
        check("note, label and section added", store.current.items.count == count + 3)
        check("section sits at the back", store.current.items.first?.type == .frame)

        CanvasView.current?.extractPalette()
        check("palette swatches added", store.current.items.filter { $0.type == .swatch }.count >= 3)

        store.edit { board in
            if let i = board.items.firstIndex(where: { $0.id == images[3].id }) { board.items[i].tags = ["warm", "wood"] }
        }
        check("tag search matches one item", store.current.items.filter { $0.matches("woo") }.count == 1)

        store.saveNow()
        let file = store.boardsDir.appendingPathComponent("\(store.currentID.uuidString).json")
        let decoded = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Board.self, from: $0) }
        check("board file round-trips", decoded?.items == store.current.items)

        let fallback = CanvasView.defaultBackground(dark: false)
        for (name, options) in [
            ("board.png", ExportOptions()),
            ("board-wide.jpg", ExportOptions(format: .jpg, size: .wide)),
            ("board-clear.png", ExportOptions(format: .png, size: .square, transparent: true)),
            ("board.pdf", ExportOptions(format: .pdf, size: .a4Landscape)),
        ] {
            let data = Exporter.data(board: store.current, options: options, fallbackBackground: fallback)
            check("export \(name)", data != nil && (try? data!.write(to: out.appendingPathComponent(name))) != nil)
        }
        CanvasView.current?.fit()
        finish(report, out)
    }

    private static func finish(_ report: [String], _ out: URL) {
        try? report.joined(separator: "\n").write(to: out.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
    }
}

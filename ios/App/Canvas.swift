// The free-form board: pan, pinch-zoom, select, move, resize, and the drawing
// of every item kind in the spec.
import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

extension Color {
    init(_ rgb: RGB) { self.init(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: 1) }
}

enum BoardStyle {
    /// Spec default when a board has no `background`: follow light/dark (same colours as the Mac app).
    static func background(_ board: Board?, scheme: ColorScheme) -> RGB {
        RGB(hex: board?.background) ?? RGB(hex: scheme == .dark ? "#17171A" : "#F2F1ED")!
    }

    /// Black or white, whichever reads better on top of `rgb`.
    static func ink(on rgb: RGB) -> Color {
        (0.299 * rgb.r + 0.587 * rgb.g + 0.114 * rgb.b) > 0.6 ? Color(white: 0.1) : .white
    }
}

// MARK: - Screen

struct CanvasScreen: View {
    let boardID: String

    @EnvironmentObject private var library: Library
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var displayScale
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss

    // View transform: screen = board * zoom + offset
    @State private var zoom: CGFloat = 1
    @State private var offset: CGPoint = .zero
    @State private var viewSize: CGSize = .zero
    @State private var fitted = false
    @State private var userMoved = false

    @State private var selection: String?
    /// The selected item with its uncommitted geometry while a finger is moving it.
    @State private var live: Item?
    @State private var dragOrigin: Item?
    @State private var mode = DragMode.idle
    @State private var playing: String?

    @State private var showPhotos = false
    @State private var photoPicks: [PhotosPickerItem] = []
    @State private var showLinkPrompt = false
    @State private var linkText = ""
    @State private var noteDraft: NoteDraft?
    @State private var confirmTidy = false
    @State private var busy = 0

    private enum DragMode { case idle, canvas, move, resize }

    private var board: Board? { library.board(boardID) }
    private var background: RGB { BoardStyle.background(board, scheme: scheme) }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                if let board {
                    itemsLayer(board, size: geo.size)
                    selectionLayer(board)
                }
                GestureLayer(handler: gestures)
                if let board, board.items.isEmpty {
                    emptyState.allowsHitTesting(false)
                }
            }
            .clipped()
            .onAppear { viewSize = geo.size; fitIfNeeded() }
            .onChange(of: geo.size) { _, size in
                viewSize = size
                // Layout settles (or the phone rotates) before the user has moved anything: keep it fitted.
                if fitted && !userMoved { fit() } else { fitIfNeeded() }
            }
        }
        .ignoresSafeArea(edges: .bottom)
        .background(Color(background).ignoresSafeArea())
        .overlay(alignment: .bottom) { selectionBar }
        .ignoresSafeArea(.keyboard)
        .overlay(alignment: .top) {
            if busy > 0 {
                ProgressView().padding(10).background(.regularMaterial, in: Capsule()).padding(.top, 8)
            }
        }
        .navigationTitle(board?.name ?? "Board")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbar { toolbar }
        .photosPicker(isPresented: $showPhotos, selection: $photoPicks, maxSelectionCount: 30, matching: .images)
        .onChange(of: photoPicks) { _, picks in addPhotos(picks) }
        .alert("Add from link", isPresented: $showLinkPrompt) {
            TextField("https://…", text: $linkText)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .keyboardType(.URL)
            Button("Add") { addLink(linkText) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("An image address, or a page such as a Pinterest pin link.")
        }
        .confirmationDialog("Tidy this board?", isPresented: $confirmTidy, titleVisibility: .visible) {
            Button("Tidy into columns") { tidy() }
        } message: {
            Text("Every item is moved into four neat columns. Frames stay where they are.")
        }
        .sheet(item: $noteDraft) { draft in
            NoteEditor(draft: draft) { saveNote($0) }
        }
        .onAppear { library.currentBoardID = boardID }
        .onChange(of: board == nil) { _, gone in if gone { dismiss() } }
        .onChange(of: board?.items.map(\.id)) { _, ids in
            if let selection, ids?.contains(selection) != true { self.selection = nil }
            if let playing, ids?.contains(playing) != true { self.playing = nil }
            fitIfNeeded()
        }
    }

    // MARK: Layers

    private func current(_ item: Item) -> Item {
        if let live, live.id == item.id { return live }
        return item
    }

    private func screenRect(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * zoom + offset.x, y: rect.minY * zoom + offset.y,
               width: rect.width * zoom, height: rect.height * zoom)
    }

    private func itemsLayer(_ board: Board, size: CGSize) -> some View {
        let visible = CGRect(origin: .zero, size: size).insetBy(dx: -120, dy: -120)
        let ink = BoardStyle.ink(on: background)
        return ForEach(board.drawOrder.map(current).filter { screenRect($0.bounds).intersects(visible) }) { item in
            ItemView(item: item, zoom: zoom, cornerRadius: board.effectiveCornerRadius, ink: ink,
                     files: library.files, displayScale: displayScale, isPlaying: playing == item.id)
                .frame(width: item.w * zoom, height: item.h * zoom)
                .rotationEffect(.radians(item.radians))
                .position(x: item.center.x * zoom + offset.x, y: item.center.y * zoom + offset.y)
        }
    }

    @ViewBuilder
    private func selectionLayer(_ board: Board) -> some View {
        if let selected = selectedItem {
            let center = CGPoint(x: selected.center.x * zoom + offset.x, y: selected.center.y * zoom + offset.y)
            let handle = handlePoint(selected)
            Rectangle()
                .strokeBorder(Color.accentColor, lineWidth: 2)
                .frame(width: selected.w * zoom + 6, height: selected.h * zoom + 6)
                .rotationEffect(.radians(selected.radians))
                .position(center)
            Circle()
                .fill(.white)
                .overlay(Circle().strokeBorder(Color.accentColor, lineWidth: 3))
                .frame(width: 22, height: 22)
                .shadow(color: .black.opacity(0.25), radius: 2, y: 1)
                .position(handle)
        }
    }

    private var selectedItem: Item? {
        guard let selection, let item = board?.items.first(where: { $0.id == selection }) else { return nil }
        return current(item)
    }

    /// Screen position of the resize handle: the item's bottom-right corner.
    private func handlePoint(_ item: Item) -> CGPoint {
        let corner = Geometry.rotate(CGPoint(x: item.w / 2, y: item.h / 2), by: item.radians)
        return CGPoint(x: (item.center.x + corner.x) * zoom + offset.x, y: (item.center.y + corner.y) * zoom + offset.y)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "square.on.square.dashed").font(.system(size: 44, weight: .light))
            Text("Nothing here yet").font(.title3.weight(.semibold))
            Text("In the Pinterest app or Safari, tap Share, then **Binterez**, and the image lands on this board.\n\nOr tap **+** to add photos, paste, write a note or add from a link.")
                .font(.callout)
                .multilineTextAlignment(.center)
        }
        .foregroundStyle(BoardStyle.ink(on: background).opacity(0.75))
        .padding(32)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: Toolbars

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { withAnimation(.easeOut(duration: 0.25)) { fit() } } label: {
                Label("Zoom to Fit", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            Button { confirmTidy = true } label: {
                Label("Tidy", systemImage: "rectangle.3.group")
            }
            .disabled(board?.items.isEmpty != false)
            Menu {
                Button { showPhotos = true } label: { Label("Photos", systemImage: "photo.on.rectangle") }
                Button { paste() } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                Button { noteDraft = NoteDraft() } label: { Label("Add Note", systemImage: "note.text") }
                Button { linkText = ""; showLinkPrompt = true } label: { Label("Add from Link", systemImage: "link") }
            } label: {
                Label("Add", systemImage: "plus")
            }
        }
    }

    @ViewBuilder
    private var selectionBar: some View {
        if let item = selectedItem, mode == .idle {
            HStack(spacing: 4) {
                barButton("Front", "square.3.layers.3d.top.filled") { bringToFront(item.id) }
                barButton("Duplicate", "plus.square.on.square") { duplicate(item.id) }
                if item.kind == .note || item.kind == .frame {
                    barButton("Edit", "pencil") { noteDraft = NoteDraft(item: item) }
                }
                if let source = item.source.flatMap(URL.init(string:)), Importer.isWebURL(source) {
                    barButton("Source", "safari") { openURL(source) }
                }
                barButton("Delete", "trash", role: .destructive) { delete(item.id) }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.regularMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private func barButton(_ title: String, _ symbol: String, role: ButtonRole? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(role: role, action: action) {
            VStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 18))
                Text(title).font(.caption2)
            }
            .frame(minWidth: 58, minHeight: 44)
        }
        .tint(role == .destructive ? .red : .primary)
    }

    // MARK: View transform

    private func boardPoint(_ screen: CGPoint) -> CGPoint {
        CGPoint(x: (screen.x - offset.x) / zoom, y: (screen.y - offset.y) / zoom)
    }

    private func fitIfNeeded() {
        guard !fitted, viewSize.width > 0, let board, library.loaded else { return }
        if board.items.isEmpty { return }       // fit once there is something to show
        fitted = true
        fit()
    }

    /// "Zoom to fit": the whole board, centred.
    private func fit() {
        guard viewSize.width > 0, viewSize.height > 0 else { return }
        guard let box = board?.contentBounds, box.width > 0, box.height > 0 else {
            zoom = 1
            offset = CGPoint(x: 24, y: 24)
            return
        }
        userMoved = false
        let margin: CGFloat = 20
        let z = min((viewSize.width - margin * 2) / box.width, (viewSize.height - margin * 2) / box.height)
        zoom = min(max(z, 0.02), 2)
        offset = CGPoint(x: viewSize.width / 2 - box.midX * zoom, y: viewSize.height / 2 - box.midY * zoom)
    }

    /// Scrolls just enough to show a newly added item.
    private func reveal(_ id: String) {
        guard let item = board?.items.first(where: { $0.id == id }), viewSize.width > 0 else { return }
        fitted = true
        userMoved = true
        let visible = CGRect(origin: .zero, size: viewSize).insetBy(dx: 12, dy: 12)
        guard !visible.contains(screenRect(item.bounds)) else { return }
        withAnimation(.easeOut(duration: 0.3)) {
            if screenRect(item.bounds).width > visible.width || board?.items.count == 1 {
                fit()
            } else {
                offset = CGPoint(x: viewSize.width / 2 - item.center.x * zoom,
                                 y: viewSize.height / 2 - item.center.y * zoom)
            }
        }
    }

    // MARK: Gestures

    private func hitTest(_ screen: CGPoint) -> Item? {
        guard let board else { return nil }
        let point = boardPoint(screen)
        return board.drawOrder.reversed().first { item in
            item.kind == .frame ? item.frameEdgeContains(point, band: 24 / zoom) : item.contains(point, slop: 4 / zoom)
        }
    }

    private var gestures: GestureLayer.Handler {
        GestureLayer.Handler(
            tap: { point in
                if let item = hitTest(point) {
                    selection = item.id
                    if item.kind == .video { playing = playing == item.id ? nil : item.id }
                } else {
                    selection = nil
                    playing = nil
                }
            },
            panBegan: { start in
                if let selected = selectedItem {
                    let handle = handlePoint(selected)
                    if hypot(start.x - handle.x, start.y - handle.y) <= 30 {
                        beginDrag(selected, .resize)
                        return
                    }
                    if selected.contains(boardPoint(start), slop: 6 / zoom) {
                        beginDrag(selected, .move)
                        return
                    }
                }
                mode = .canvas
            },
            panChanged: { total, delta in
                switch mode {
                case .canvas, .idle:
                    userMoved = true
                    offset.x += delta.width
                    offset.y += delta.height
                case .move:
                    moveLive(by: total)
                case .resize:
                    resizeLive(by: total)
                }
            },
            panEnded: { endDrag() },
            pinchBegan: {
                if mode == .move || mode == .resize { endDrag() }
                mode = .canvas
            },
            pinchChanged: { scale, center in
                userMoved = true
                let next = min(max(zoom * scale, 0.02), 8)
                let ratio = next / zoom
                offset = CGPoint(x: center.x - (center.x - offset.x) * ratio, y: center.y - (center.y - offset.y) * ratio)
                zoom = next
            },
            pinchEnded: { if mode == .canvas { mode = .idle } },
            longPressBegan: { point in
                // Press and hold picks an item up without selecting it first.
                guard let item = hitTest(point) else { return false }
                selection = item.id
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                beginDrag(current(item), .move)
                return true
            }
        )
    }

    private func beginDrag(_ item: Item, _ newMode: DragMode) {
        dragOrigin = item
        live = item
        mode = newMode
    }

    private func moveLive(by translation: CGSize) {
        guard var item = dragOrigin else { return }
        item.x += translation.width / zoom
        item.y += translation.height / zoom
        live = item
    }

    /// Drags the bottom-right corner; the top-left corner stays put on screen,
    /// also for rotated items. Images and videos keep their aspect ratio.
    private func resizeLive(by translation: CGSize) {
        guard let origin = dragOrigin else { return }
        let delta = Geometry.rotate(CGPoint(x: translation.width / zoom, y: translation.height / zoom),
                                    by: -origin.radians)
        var w = max(origin.w + delta.x, 24)
        var h = max(origin.h + delta.y, 24)
        if origin.kind == .image || origin.kind == .video {
            let scale = max(w / origin.w, h / origin.h)
            w = origin.w * scale
            h = origin.h * scale
        }
        let anchor = Geometry.rotate(CGPoint(x: -origin.w / 2, y: -origin.h / 2), by: origin.radians)
        let topLeft = CGPoint(x: origin.center.x + anchor.x, y: origin.center.y + anchor.y)
        let toCenter = Geometry.rotate(CGPoint(x: w / 2, y: h / 2), by: origin.radians)
        var item = origin
        item.w = w
        item.h = h
        item.x = topLeft.x + toCenter.x - w / 2
        item.y = topLeft.y + toCenter.y - h / 2
        live = item
    }

    private func endDrag() {
        defer {
            live = nil
            dragOrigin = nil
            mode = .idle
        }
        guard mode == .move || mode == .resize, let item = live, item != dragOrigin else { return }
        library.update(boardID) { board in
            guard let index = board.items.firstIndex(where: { $0.id == item.id }) else { return }
            board.items[index].x = (item.x * 10).rounded() / 10
            board.items[index].y = (item.y * 10).rounded() / 10
            board.items[index].w = (item.w * 10).rounded() / 10
            board.items[index].h = (item.h * 10).rounded() / 10
        }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()     // the "drop" tick
    }

    // MARK: Item actions

    private func bringToFront(_ id: String) {
        library.update(boardID) { board in
            guard let index = board.items.firstIndex(where: { $0.id == id }) else { return }
            board.items.append(board.items.remove(at: index))
        }
    }

    private func duplicate(_ id: String) {
        var copyID: String?
        library.update(boardID) { board in
            guard var copy = board.items.first(where: { $0.id == id }) else { return }
            copy.id = UUID().uuidString
            copy.x += 24
            copy.y += 24
            board.items.append(copy)
            copyID = copy.id
        }
        selection = copyID ?? selection
    }

    private func delete(_ id: String) {
        selection = nil
        library.update(boardID) { $0.items.removeAll { $0.id == id } }   // the media file is left for GC
        UIImpactFeedbackGenerator(style: .rigid).impactOccurred()
    }

    private func tidy() {
        selection = nil
        library.update(boardID) { $0.items = Masonry.tidy($0.items, gap: $0.effectiveGap) }
        withAnimation(.easeOut(duration: 0.25)) { fit() }
    }

    // MARK: Adding

    private func added(_ id: String?) {
        guard let id else { return }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        selection = id
        reveal(id)
    }

    private func addPhotos(_ picks: [PhotosPickerItem]) {
        guard !picks.isEmpty else { return }
        photoPicks = []
        busy += 1
        Task {
            var last: String?
            var failed = 0
            for pick in picks {
                if let data = try? await pick.loadTransferable(type: Data.self),
                   let id = await library.addImage(data, source: nil, to: boardID) {
                    last = id
                } else {
                    failed += 1
                }
            }
            busy -= 1
            if failed > 0 { library.notice = "\(failed) photo\(failed == 1 ? "" : "s") couldn't be added" }
            added(last)
        }
    }

    private func paste() {
        let pasteboard = UIPasteboard.general
        if pasteboard.hasImages {
            let types = ["com.compuserve.gif", "public.png", "public.jpeg", "public.heic", "org.webmproject.webp"]
            let data = types.lazy.compactMap { pasteboard.data(forPasteboardType: $0) }.first
                ?? pasteboard.image?.pngData()
            if let data {
                busy += 1
                Task {
                    let id = await library.addImage(data, source: nil, to: boardID)
                    busy -= 1
                    if id == nil { library.notice = "Couldn't read the image on the clipboard" }
                    added(id)
                }
                return
            }
        }
        if let url = pasteboard.url, Importer.isWebURL(url) {
            addLink(url.absoluteString)
        } else if let text = pasteboard.string, let url = Importer.firstLink(in: text) {
            addLink(url.absoluteString)
        } else {
            library.notice = "No image or link on the clipboard"
        }
    }

    private func addLink(_ text: String) {
        guard let url = Importer.firstLink(in: text) else {
            library.notice = "That isn't a web link"
            return
        }
        busy += 1
        Task {
            do {
                let found = try await Importer.resolve(url)
                added(await library.addImage(found.data, source: found.source, to: boardID))
            } catch {
                library.notice = error.localizedDescription
            }
            busy -= 1
        }
    }

    private func saveNote(_ draft: NoteDraft) {
        let text = draft.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if let id = draft.itemID {
            library.update(boardID) { board in
                guard let index = board.items.firstIndex(where: { $0.id == id }) else { return }
                board.items[index].text = text
                board.items[index].color = draft.color
            }
        } else {
            var item = Item.note(text: text, color: draft.color)
            library.update(boardID) { board in
                let spot = Masonry.nextSpot(in: board.items, gap: board.effectiveGap)
                item.x = spot.x
                item.y = spot.y
                board.items.append(item)
            }
            added(item.id)
        }
    }
}

// MARK: - Note editor

struct NoteDraft: Identifiable {
    let id = UUID()
    var itemID: String?
    var text = ""
    var color: String?
    var isFrame = false

    init() {}

    init(item: Item) {
        itemID = item.id
        text = item.text ?? ""
        color = item.color
        isFrame = item.kind == .frame
    }
}

private struct NoteEditor: View {
    @State var draft: NoteDraft
    let onSave: (NoteDraft) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private static let palette = ["#FFE08A", "#FFB3A7", "#B8E0C2", "#A9D3F2", "#D9C2F0", "#22252B"]

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                TextEditor(text: $draft.text)
                    .focused($focused)
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .background(RGB(hex: draft.color).map { Color($0) } ?? Color(.secondarySystemBackground),
                                in: RoundedRectangle(cornerRadius: 10))
                    .foregroundStyle(RGB(hex: draft.color).map { BoardStyle.ink(on: $0) } ?? Color.primary)
                    .frame(minHeight: 120)
                HStack(spacing: 12) {
                    swatch(nil)
                    ForEach(Self.palette, id: \.self) { swatch($0) }
                }
            }
            .padding()
            .navigationTitle(draft.itemID == nil ? "New Note" : (draft.isFrame ? "Frame Title" : "Edit Note"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(draft); dismiss() }
                        .disabled(draft.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear { focused = true }
        }
        .presentationDetents([.medium])
    }

    private func swatch(_ hex: String?) -> some View {
        Button { draft.color = hex } label: {
            ZStack {
                if let rgb = RGB(hex: hex) {
                    Circle().fill(Color(rgb))
                } else {
                    Circle().strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                    Image(systemName: "textformat").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 34, height: 34)
            .overlay { if draft.color == hex { Circle().strokeBorder(Color.accentColor, lineWidth: 3).padding(-4) } }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(hex == nil ? "No background" : "Colour \(hex!)")
    }
}

// MARK: - Items

/// Draws one item at the current zoom. The parent sets its frame, rotation and position.
struct ItemView: View {
    let item: Item
    let zoom: CGFloat
    let cornerRadius: Double
    /// Readable colour on the board background.
    let ink: Color
    let files: LibraryFiles
    let displayScale: CGFloat
    let isPlaying: Bool

    private var size: CGSize { CGSize(width: item.w * zoom, height: item.h * zoom) }

    var body: some View {
        switch item.kind {
        case .image: image
        case .video: video
        case .note: note
        case .swatch: swatch
        case .frame: frame
        case .unknown: placeholder("questionmark.square.dashed", "Needs a newer Binterez")
        }
    }

    // MARK: Media

    private var crop: Crop { item.crop?.sanitized ?? .full }

    /// Pixels needed for the whole (uncropped) image at this zoom, as a cache bucket.
    private var maxPixel: Int {
        let c = crop
        return ImageCache.bucket(for: max(size.width / c.w, size.height / c.h) * displayScale)
    }

    private var image: some View {
        MediaLoader(name: item.file, files: files, maxPixel: maxPixel) { loaded, state in
            if let loaded {
                cropped(loaded)
            } else {
                mediaPlaceholder(state, symbol: "photo")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius * zoom, style: .continuous))
    }

    /// Shows the crop region of the upright image, then applies the flips.
    private func cropped(_ image: UIImage) -> some View {
        let c = crop
        let full = CGSize(width: size.width / c.w, height: size.height / c.h)
        return Image(uiImage: image)
            .resizable()
            .interpolation(.medium)
            .frame(width: full.width, height: full.height)
            .offset(x: -c.x * full.width, y: -c.y * full.height)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .clipped()
            .scaleEffect(x: item.flipH == true ? -1 : 1, y: item.flipV == true ? -1 : 1)
    }

    private var video: some View {
        // No poster: ImageCache pulls the first frame out of the video file itself.
        MediaLoader(name: item.poster ?? item.file, files: files, maxPixel: maxPixel) { loaded, state in
            ZStack {
                if let loaded {
                    Image(uiImage: loaded).resizable().frame(width: size.width, height: size.height)
                } else {
                    mediaPlaceholder(state, symbol: "film")
                }
                if isPlaying, let file = item.file, files.mediaState(file) == .ready {
                    LoopingVideo(url: files.mediaURL(file))
                } else {
                    let badge = min(max(min(size.width, size.height) * 0.28, 14), 64)
                    Image(systemName: "play.fill")
                        .font(.system(size: badge * 0.42))
                        .foregroundStyle(.white)
                        .frame(width: badge, height: badge)
                        .background(.black.opacity(0.55), in: Circle())
                }
            }
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius * zoom, style: .continuous))
    }

    private func mediaPlaceholder(_ state: MediaState, symbol: String) -> some View {
        Group {
            switch state {
            case .loading, .ready: placeholder(nil, nil)
            case .downloading: placeholder("icloud.and.arrow.down", "Downloading")
            case .missing: placeholder(symbol, "Missing file", slashed: true)
            }
        }
    }

    private func placeholder(_ symbol: String?, _ caption: String?, slashed: Bool = false) -> some View {
        let small = min(size.width, size.height)
        return ZStack {
            RoundedRectangle(cornerRadius: cornerRadius * zoom, style: .continuous)
                .fill(ink.opacity(0.07))
            RoundedRectangle(cornerRadius: cornerRadius * zoom, style: .continuous)
                .strokeBorder(ink.opacity(0.3), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            if let symbol, small > 26 {
                VStack(spacing: 6) {
                    Image(systemName: symbol)
                        .symbolVariant(slashed ? .slash : .none)
                        .font(.system(size: min(small * 0.26, 34)))
                    if let caption, small > 90 { Text(caption).font(.system(size: min(small * 0.09, 13))) }
                }
                .foregroundStyle(ink.opacity(0.5))
            }
        }
        .frame(width: size.width, height: size.height)
    }

    // MARK: Note, swatch, frame

    private var note: some View {
        let fill = RGB(hex: item.color)
        let padding = (fill == nil ? 4 : 12) * zoom
        return Text(item.text ?? "")
            .font(.system(size: max((item.fontSize ?? 16) * zoom, 1), weight: fill == nil ? .semibold : .regular))
            .foregroundStyle(fill.map { BoardStyle.ink(on: $0) } ?? ink)
            .multilineTextAlignment(.leading)
            .padding(padding)
            .frame(width: size.width, height: size.height, alignment: .topLeading)
            .background { if let fill { Color(fill) } }
            .clipShape(RoundedRectangle(cornerRadius: (fill == nil ? 0 : 4) * zoom, style: .continuous))
            .shadow(color: .black.opacity(fill == nil ? 0 : 0.12), radius: 3 * zoom, y: 1 * zoom)
    }

    private var swatch: some View {
        let rgb = RGB(hex: item.color) ?? RGB(hex: "#888888")!
        let label = 22 * zoom
        return VStack(spacing: 0) {
            Color(rgb)
            Text(item.color.flatMap { RGB(hex: $0)?.hex } ?? item.color ?? "")
                .font(.system(size: max(min(11 * zoom, size.width / 6.2), 1), weight: .medium, design: .monospaced))
                .foregroundStyle(Color(white: 0.15))
                .frame(maxWidth: .infinity)
                .frame(height: label)
                .background(.white)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 6 * zoom, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6 * zoom, style: .continuous).strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.12), radius: 3 * zoom, y: 1 * zoom)
    }

    private var frame: some View {
        let tint = RGB(hex: item.color).map { Color($0) } ?? ink.opacity(0.55)
        return ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 10 * zoom, style: .continuous).fill(tint.opacity(0.10))
            RoundedRectangle(cornerRadius: 10 * zoom, style: .continuous)
                .strokeBorder(tint.opacity(0.7), lineWidth: max(1.5 * zoom, 1))
            // Title sits just above the top edge, like on the Mac.
            Text(item.text ?? "")
                .font(.system(size: max(14 * zoom, 1), weight: .semibold))
                .foregroundStyle(tint)
                .lineLimit(1)
                .fixedSize()
                .offset(x: 6 * zoom, y: -22 * zoom)
        }
        .frame(width: size.width, height: size.height)
    }
}

/// A muted, looping AVPlayer for one video item.
private struct LoopingVideo: UIViewRepresentable {
    let url: URL

    final class PlayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
        var player: AVQueuePlayer?
        var looper: AVPlayerLooper?
    }

    func makeUIView(context: Context) -> PlayerView {
        let view = PlayerView()
        let player = AVQueuePlayer()
        player.isMuted = true
        view.looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: url))
        view.player = player
        view.playerLayer.player = player
        view.playerLayer.videoGravity = .resize
        view.isUserInteractionEnabled = false
        player.play()
        return view
    }

    func updateUIView(_ view: PlayerView, context: Context) {}

    static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
        view.player?.pause()
        view.looper = nil
        view.player = nil
    }
}

// MARK: - Gesture layer

/// One transparent UIKit view takes every touch on the canvas and reports
/// taps, one- or two-finger pans, pinches and long presses in screen points.
/// SwiftUI's own gestures cannot pan and pinch at the same time.
struct GestureLayer: UIViewRepresentable {
    struct Handler {
        var tap: (CGPoint) -> Void
        /// Gets the point where the finger first went down.
        var panBegan: (CGPoint) -> Void
        /// Total translation since the start, and the change since the last call.
        var panChanged: (_ total: CGSize, _ delta: CGSize) -> Void
        var panEnded: () -> Void
        var pinchBegan: () -> Void
        var pinchChanged: (_ scale: CGFloat, _ center: CGPoint) -> Void
        var pinchEnded: () -> Void
        /// Returns true when the press picked something up; pans then move it.
        var longPressBegan: (CGPoint) -> Bool
    }

    var handler: Handler

    func makeCoordinator() -> Coordinator { Coordinator(handler) }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        view.isMultipleTouchEnabled = true
        let c = context.coordinator

        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        let pan = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.pan(_:)))
        pan.maximumNumberOfTouches = 2
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch(_:)))
        let press = UILongPressGestureRecognizer(target: c, action: #selector(Coordinator.press(_:)))
        press.minimumPressDuration = 0.3
        for recognizer in [tap, pan, pinch, press] as [UIGestureRecognizer] {
            recognizer.delegate = c
            view.addGestureRecognizer(recognizer)
        }
        c.pan = pan
        c.pinch = pinch
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.handler = handler
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var handler: Handler
        weak var pan: UIPanGestureRecognizer?
        weak var pinch: UIPinchGestureRecognizer?
        private var lastTranslation = CGPoint.zero
        private var pressStart = CGPoint.zero
        private var pressActive = false

        init(_ handler: Handler) { self.handler = handler }

        @objc func tap(_ g: UITapGestureRecognizer) {
            handler.tap(g.location(in: g.view))
        }

        @objc func pan(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view)
            switch g.state {
            case .began:
                let now = g.location(in: g.view)
                lastTranslation = t
                handler.panBegan(CGPoint(x: now.x - t.x, y: now.y - t.y))
                handler.panChanged(CGSize(width: t.x, height: t.y), CGSize(width: t.x, height: t.y))
            case .changed:
                handler.panChanged(CGSize(width: t.x, height: t.y),
                                   CGSize(width: t.x - lastTranslation.x, height: t.y - lastTranslation.y))
                lastTranslation = t
            case .ended, .cancelled, .failed:
                handler.panEnded()
            default: break
            }
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            switch g.state {
            case .began:
                handler.pinchBegan()
                g.scale = 1
            case .changed:
                guard g.numberOfTouches >= 2 else { return }
                handler.pinchChanged(g.scale, g.location(in: g.view))
                g.scale = 1
            case .ended, .cancelled, .failed:
                handler.pinchEnded()
            default: break
            }
        }

        @objc func press(_ g: UILongPressGestureRecognizer) {
            let p = g.location(in: g.view)
            switch g.state {
            case .began:
                pressStart = p
                pressActive = handler.longPressBegan(p)
            case .changed:
                guard pressActive else { return }
                let total = CGSize(width: p.x - pressStart.x, height: p.y - pressStart.y)
                handler.panChanged(total, .zero)
            case .ended, .cancelled, .failed:
                if pressActive { handler.panEnded() }
                pressActive = false
            default: break
            }
        }

        /// Pan and pinch work together; everything else is exclusive.
        func gestureRecognizer(_ a: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
            (a === pan && b === pinch) || (a === pinch && b === pan)
        }
    }
}

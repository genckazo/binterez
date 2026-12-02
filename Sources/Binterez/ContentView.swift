import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var pinned = false
    @State private var renaming: UUID?
    @State private var draftName = ""
    @State private var deleting: Board?
    @State private var showStyle = false
    @State private var showExport = false
    @FocusState private var nameFocused: Bool

    private var canvas: CanvasView? { CanvasView.current }
    private var query: String { store.search.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<UUID?>(
                get: { store.currentID },
                set: { if let id = $0 { store.currentID = id } }
            )) {
                ForEach(store.boards) { board in
                    row(board)
                        .tag(board.id)
                        .contextMenu {
                            Button("Rename") { beginRename(board) }
                            Button(board.storeEnabled == true ? "Disable Store Publishing" : "Enable Store Publishing") {
                                store.edit(board.id) { $0.storeEnabled = $0.storeEnabled != true }
                            }
                            Button("Delete…", role: .destructive) { deleting = board }
                                .disabled(store.boards.count < 2)
                        }
                }
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 190, max: 280)
            .safeAreaInset(edge: .bottom) {
                Button {
                    store.addBoard()
                } label: {
                    Label("New Board", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(12)
            }
        } detail: {
            ZStack {
                CanvasRepresentable()
                if store.current.items.isEmpty { emptyHint }
            }
            .navigationTitle(store.current.name)
            .navigationSubtitle(subtitle)
            .searchable(text: $store.search, prompt: "Tags, notes, sources")
            .toolbar { toolbar }
        }
        .onChange(of: pinned) { on in
            canvas?.window?.level = on ? .floating : .normal
        }
        .onReceive(NotificationCenter.default.publisher(for: .showExport)) { _ in showExport = true }
        .sheet(isPresented: $showExport) { ExportSheet() }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")” and its \(deleting?.items.count ?? 0) items?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete Board", role: .destructive) {
                if let deleting { store.deleteBoard(deleting.id) }
                deleting = nil
            }
        } message: {
            Text("This can't be undone.")
        }
    }

    private var subtitle: String {
        let count = store.current.items.count
        guard !query.isEmpty else { return "\(count) items" }
        return "\(store.current.items.filter { $0.matches(query) }.count) of \(count) match"
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup {
            Menu {
                Button("Text") { canvas?.addNote(sticky: false) }
                Button("Sticky Note") { canvas?.addNote(sticky: true) }
                Button("Section") { canvas?.addFrame() }
                Divider()
                Button("Screenshot…") { Importer.slapScreenshot() }
                Button("Paste") { canvas?.paste(nil) }
            } label: {
                Label("Add", systemImage: "plus")
            }
            .help("Add text, a note, a section or a screenshot")

            Button { store.edit { Layout.tidy(&$0) }; canvas?.fit() } label: {
                Label("Tidy", systemImage: "square.grid.2x2")
            }
            .help("Snap everything back into a neat grid")

            Button { canvas?.fit() } label: {
                Label("Fit", systemImage: "arrow.up.left.and.arrow.down.right")
            }
            .help("Zoom to show the whole board")

            Button { canvas?.extractPalette() } label: {
                Label("Palette", systemImage: "paintpalette")
            }
            .help("Add colour swatches from the selected pictures, or the whole board")

            Button { showStyle.toggle() } label: {
                Label("Board Style", systemImage: "slider.horizontal.3")
            }
            .help("Background, spacing and corner rounding")
            .popover(isPresented: $showStyle, arrowEdge: .bottom) { BoardStyle().environmentObject(store) }

            Toggle(isOn: $pinned) {
                Label("Keep on Top", systemImage: pinned ? "pin.fill" : "pin")
            }
            .help("Float this window above your browser")

            Menu {
                Button("Export Image or PDF…") { showExport = true }
                Button("Copy Board as Image") { Exporter.copyToClipboard() }
                Divider()
                Button("Share Board File…") { BoardFile.share() }
                Button("Import Board File…") { BoardFile.pickAndImport() }
            } label: {
                Label("Export", systemImage: "square.and.arrow.up")
            }
            .help("Export or share this board")
        }
    }

    private func beginRename(_ board: Board) {
        draftName = board.name
        renaming = board.id
        nameFocused = true
    }

    private func commitRename() {
        if let id = renaming, !draftName.trimmingCharacters(in: .whitespaces).isEmpty {
            store.renameBoard(id, to: draftName)
        }
        renaming = nil
    }

    @ViewBuilder
    private func row(_ board: Board) -> some View {
        if renaming == board.id {
            TextField("Name", text: $draftName)
                .focused($nameFocused)
                .onSubmit(commitRename)
                .onChange(of: nameFocused) { focused in if !focused { commitRename() } }
        } else {
            HStack {
                Text(board.name).lineLimit(1)
                if board.storeEnabled == true {
                    Image(systemName: "storefront")
                        .foregroundStyle(.secondary)
                        .help("Store publishing enabled")
                        .accessibilityLabel("Store publishing enabled")
                }
                Spacer()
                Text(query.isEmpty ? "\(board.items.count)" : "\(board.items.filter { $0.matches(query) }.count)")
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
    }

    private var emptyHint: some View {
        VStack(spacing: 10) {
            Image(systemName: "hand.tap")
                .font(.system(size: 34, weight: .light))
            Text("Nothing slapped yet")
                .font(.title3.weight(.semibold))
            Text("On Pinterest, hover a pin and press **S** or click **Slap**.\nYou can also drag images in, paste with ⌘V,\nor copy an image anywhere and press \(HotAction.clipboard.shortcut?.label ?? "your clipboard shortcut").")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(30)
        .allowsHitTesting(false)
    }
}

private struct BoardStyle: View {
    @EnvironmentObject var store: Store
    @State private var gap = 14.0
    @State private var radius = 6.0

    var body: some View {
        Form {
            ColorPicker("Background", selection: Binding(
                get: { Color(nsColor: CanvasView.current?.boardColor ?? .windowBackgroundColor) },
                set: { color in store.edit(undoable: false) { $0.background = NSColor(color).hex } }
            ), supportsOpacity: false)
            Button("Use Default Background") { store.edit { $0.background = nil } }
                .disabled(store.current.background == nil)
            LabeledContent("Corners") {
                Slider(value: $radius, in: 0...40) { editing in
                    if !editing { store.edit { $0.cornerRadius = radius.rounded() } }
                }
            }
            LabeledContent("Spacing") {
                Slider(value: $gap, in: 0...48) { editing in
                    if !editing { store.edit { $0.gap = gap.rounded(); Layout.tidy(&$0) } }
                }
            }
            Text("Changing the spacing tidies the board into its grid.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(width: 300)
        .onAppear {
            gap = store.current.spacing
            radius = store.current.radius
        }
    }
}

private struct ExportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var options = ExportOptions()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Export Board").font(.headline)
            Form {
                Picker("Format", selection: $options.format) {
                    ForEach(ExportOptions.Format.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Size", selection: $options.size) {
                    ForEach(ExportOptions.Size.allCases) { Text($0.rawValue).tag($0) }
                }
                Toggle("Transparent background", isOn: $options.transparent)
                    .disabled(options.format == .jpg)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save…") {
                    dismiss()
                    Exporter.save(options: options)
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

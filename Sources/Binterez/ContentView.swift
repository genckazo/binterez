import SwiftUI

struct ContentView: View {
    @EnvironmentObject var store: Store
    @State private var pinned = false
    @State private var renaming: UUID?
    @State private var deleting: Board?
    @FocusState private var nameFocused: Bool

    var body: some View {
        NavigationSplitView {
            List(selection: Binding<UUID?>(
                get: { store.currentID },
                set: { if let id = $0 { store.currentID = id } }
            )) {
                ForEach($store.boards) { $board in
                    row($board)
                        .tag(board.id)
                        .contextMenu {
                            Button("Rename") { renaming = board.id; nameFocused = true }
                            Button("Delete…", role: .destructive) { deleting = board }
                                .disabled(store.boards.count < 2)
                        }
                }
            }
            .navigationSplitViewColumnWidth(min: 150, ideal: 180, max: 260)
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
            .navigationSubtitle("\(store.current.items.count) images")
            .toolbar {
                ToolbarItemGroup {
                    Button { store.tidy(); CanvasView.current?.fit() } label: {
                        Label("Tidy", systemImage: "square.grid.2x2")
                    }
                    .help("Snap everything back into a neat grid")
                    Button { CanvasView.current?.fit() } label: {
                        Label("Fit", systemImage: "arrow.up.left.and.arrow.down.right")
                    }
                    .help("Zoom to show the whole board")
                    Toggle(isOn: $pinned) {
                        Label("Keep on Top", systemImage: pinned ? "pin.fill" : "pin")
                    }
                    .help("Float this window above your browser")
                    Button { CanvasView.current?.export() } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .help("Save the board as a PNG")
                }
            }
        }
        .onChange(of: pinned) { on in
            CanvasView.current?.window?.level = on ? .floating : .normal
        }
        .confirmationDialog(
            "Delete “\(deleting?.name ?? "")” and its \(deleting?.items.count ?? 0) images?",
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

    @ViewBuilder
    private func row(_ board: Binding<Board>) -> some View {
        if renaming == board.wrappedValue.id {
            TextField("Name", text: board.name)
                .focused($nameFocused)
                .onSubmit { renaming = nil }
                .onChange(of: nameFocused) { focused in if !focused { renaming = nil } }
        } else {
            HStack {
                Text(board.wrappedValue.name).lineLimit(1)
                Spacer()
                Text("\(board.wrappedValue.items.count)")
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
            Text("On Pinterest, hover a pin and press **S** or click **Slap**.\nYou can also drag images in, paste with ⌘V,\nor copy an image anywhere and press ⌃⌥V.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
        }
        .padding(30)
        .allowsHitTesting(false)
    }
}

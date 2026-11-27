// App entry point and everything that is not the canvas: the boards list,
// Settings (library folder / iCloud Drive) and Help.
import SwiftUI
import UIKit
import UniformTypeIdentifiers

@main
struct BinterezApp: App {
    @StateObject private var library = Library.shared
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(library)
                .task { await library.activate() }
                .onChange(of: scenePhase) { _, phase in
                    switch phase {
                    case .active:
                        Task { await library.activate() }
                    case .background:
                        // Finish pending writes before the app is suspended.
                        let token = UIApplication.shared.beginBackgroundTask()
                        Task {
                            await library.deactivate()
                            UIApplication.shared.endBackgroundTask(token)
                        }
                    default: break
                    }
                }
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var library: Library
    @State private var path: [String] = []

    var body: some View {
        NavigationStack(path: $path) {
            BoardsListView(path: $path)
                .navigationDestination(for: String.self) { CanvasScreen(boardID: $0) }
        }
        .overlay(alignment: .top) { toast }
        .animation(.spring(duration: 0.3), value: library.notice)
    }

    @ViewBuilder
    private var toast: some View {
        if let notice = library.notice {
            Text(notice)
                .font(.subheadline.weight(.medium))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
                .padding(.top, 6)
                .padding(.horizontal, 24)
                .transition(.move(edge: .top).combined(with: .opacity))
                .task(id: notice) {
                    try? await Task.sleep(nanoseconds: 2_600_000_000)
                    if !Task.isCancelled, library.notice == notice { library.notice = nil }
                }
                .onTapGesture { library.notice = nil }
        }
    }
}

// MARK: - Boards list

struct BoardsListView: View {
    @Binding var path: [String]
    @EnvironmentObject private var library: Library

    @State private var showSettings = false
    @State private var showHelp = false
    @State private var naming: Naming?
    @State private var nameText = ""
    @State private var deleting: Board?

    private enum Naming: Equatable {
        case new
        case rename(String)
    }

    var body: some View {
        List {
            if library.pendingBoards > 0 {
                HStack(spacing: 12) {
                    ProgressView()
                    Text(library.pendingBoards == 1 ? "Downloading 1 board from iCloud…"
                                                    : "Downloading \(library.pendingBoards) boards from iCloud…")
                        .foregroundStyle(.secondary)
                }
            }
            if let problem = library.folderProblem {
                Label(problem, systemImage: "exclamationmark.icloud")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ForEach(library.boards) { board in
                NavigationLink(value: board.id) { BoardRow(board: board) }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button(role: .destructive) { deleting = board } label: { Label("Delete", systemImage: "trash") }
                        Button { startRename(board) } label: { Label("Rename", systemImage: "pencil") }.tint(.gray)
                    }
                    .contextMenu {
                        Button { startRename(board) } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { deleting = board } label: { Label("Delete", systemImage: "trash") }
                    }
            }
            .onMove { library.moveBoards(from: $0, to: $1) }
        }
        .listStyle(.plain)
        .refreshable { await library.reload() }
        .overlay {
            if library.loaded && library.boards.isEmpty && library.pendingBoards == 0 { emptyState }
        }
        .navigationTitle("Binterez")
        .toolbar {
            ToolbarItemGroup(placement: .topBarLeading) {
                Button { showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                Button { showHelp = true } label: { Label("Help", systemImage: "questionmark.circle") }
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if library.boards.count > 1 { EditButton() }
                Button { nameText = ""; naming = .new } label: { Label("New Board", systemImage: "plus") }
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(isPresented: $showHelp) { NavigationStack { HelpView(showsDone: true) } }
        .alert(naming == .new ? "New Board" : "Rename Board",
               isPresented: Binding(get: { naming != nil }, set: { if !$0 { naming = nil } })) {
            TextField("Name", text: $nameText)
            Button(naming == .new ? "Create" : "Rename") { commitName() }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            deleting.map { "Delete “\($0.name)”?" } ?? "",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete Board", role: .destructive) {
                if let deleting { library.deleteBoard(deleting.id) }
            }
        } message: {
            Text(library.isSynced ? "The board is removed from every device that syncs this library."
                                  : "The board and its layout are removed from this iPhone.")
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No boards yet", systemImage: "square.grid.2x2")
        } description: {
            Text("Make a board, then slap images onto it: in the Pinterest app or Safari tap Share, then Binterez.")
        } actions: {
            Button("New Board") { nameText = ""; naming = .new }.buttonStyle(.borderedProminent)
            Button("How slapping works") { showHelp = true }
        }
    }

    private func startRename(_ board: Board) {
        nameText = board.name
        naming = .rename(board.id)
    }

    private func commitName() {
        let name = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        switch naming {
        case .new:
            let board = library.createBoard(named: name.isEmpty ? "Board \(library.boards.count + 1)" : name)
            path = [board.id]
        case .rename(let id):
            if !name.isEmpty { library.update(id) { $0.name = name } }
        case nil: break
        }
        naming = nil
    }
}

private struct BoardRow: View {
    let board: Board
    @EnvironmentObject private var library: Library

    var body: some View {
        HStack(spacing: 14) {
            Mosaic(board: board, files: library.files)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(board.name).font(.headline).lineLimit(2)
                Text(board.items.count == 1 ? "1 item" : "\(board.items.count) items")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }
}

/// Up to four of the board's first images in a 2×2 grid.
private struct Mosaic: View {
    let board: Board
    let files: LibraryFiles
    @Environment(\.colorScheme) private var scheme

    private var names: [String] {
        Array(board.items.lazy.compactMap { item -> String? in
            switch item.kind {
            case .image: return item.file
            case .video: return item.poster ?? item.file
            default: return nil
            }
        }.prefix(4))
    }

    var body: some View {
        let background = BoardStyle.background(board, scheme: scheme)
        GeometryReader { geo in
            let names = names
            ZStack {
                Color(background)
                if names.isEmpty {
                    Image(systemName: "square.on.square")
                        .font(.title3)
                        .foregroundStyle(BoardStyle.ink(on: background).opacity(0.35))
                } else if names.count < 4 {
                    tile(names[0], side: geo.size.width)
                } else {
                    let side = (geo.size.width - 2) / 2
                    VStack(spacing: 2) {
                        HStack(spacing: 2) { tile(names[0], side: side); tile(names[1], side: side) }
                        HStack(spacing: 2) { tile(names[2], side: side); tile(names[3], side: side) }
                    }
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.08)))
    }

    private func tile(_ name: String, side: CGFloat) -> some View {
        MediaLoader(name: name, files: files, maxPixel: 256) { image, state in
            if let image {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: state == .downloading ? "icloud.and.arrow.down" : "photo")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: side, height: side)
        .clipped()
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject private var library: Library
    @Environment(\.dismiss) private var dismiss

    @State private var picking = false
    @State private var picked: URL?
    @State private var confirmNewLibrary = false
    @State private var offerCopy = false
    @State private var localCount = 0
    @State private var working = false
    @State private var errorText: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 6) {
                        Text("Library")
                        Spacer()
                        Image(systemName: library.isSynced ? "folder" : "iphone")
                        Text(library.folderName ?? "On My iPhone").lineLimit(1)
                    }
                    .foregroundStyle(.primary)
                    Button { picking = true } label: {
                        Label("Choose Library Folder…", systemImage: "folder.badge.gearshape")
                    }
                    if library.isSynced {
                        if localCount > 0 {
                            Button { offerCopy = true } label: {
                                Label("Copy \(localCount) Board\(localCount == 1 ? "" : "s") from This iPhone…",
                                      systemImage: "square.and.arrow.down.on.square")
                            }
                        }
                        Button(role: .destructive) {
                            run { await library.useLocalLibrary() }
                        } label: {
                            Label("Stop Using This Folder", systemImage: "iphone")
                        }
                    }
                    if let problem = library.folderProblem {
                        Label(problem, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
                    }
                } header: {
                    Text("Sync with iCloud Drive")
                } footer: {
                    Text("Boards are plain files in a library folder. To sync with your Mac, pick the same “Binterez” folder in iCloud Drive that the Mac app uses (Mac: Settings → Library → iCloud Drive). Without a chosen folder, boards stay on this iPhone, in Files → On My iPhone → Binterez.")
                }

                Section {
                    NavigationLink { HelpView(showsDone: false) } label: {
                        Label("How to Slap and Sync", systemImage: "questionmark.circle")
                    }
                    LabeledContent("Share extension") {
                        Text(AppGroup.inbox() == nil ? "Unavailable" : "Ready")
                            .foregroundStyle(AppGroup.inbox() == nil ? .orange : .secondary)
                    }
                } footer: {
                    if AppGroup.inbox() == nil {
                        Text("This build has no App Group, so Share → Binterez can't hand images to the app. Build it in Xcode with your team selected (see ios/README.md).")
                    }
                }

                Section {
                    LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .disabled(working)
            .overlay { if working { ProgressView().controlSize(.large) } }
            .onAppear { localCount = library.localBoardCount() }
            .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
                switch result {
                case .success(let url):
                    picked = url
                    if library.isLibrary(url) { switchTo(url) } else { confirmNewLibrary = true }
                case .failure(let error):
                    errorText = error.localizedDescription
                }
            }
            .confirmationDialog("Start a new library here?", isPresented: $confirmNewLibrary, titleVisibility: .visible) {
                Button("Use “\(picked.map { FileManager.default.displayName(atPath: $0.path) } ?? "folder")”") { if let picked { switchTo(picked) } }
            } message: {
                Text("This folder has no Binterez boards yet. If you meant to sync with your Mac, pick the “Binterez” folder the Mac app created in iCloud Drive instead.")
            }
            .confirmationDialog("Copy your boards into this folder?", isPresented: $offerCopy, titleVisibility: .visible) {
                Button("Copy \(localCount) Board\(localCount == 1 ? "" : "s")") {
                    run {
                        let copied = await library.copyLocalBoards()
                        library.notice = copied == 1 ? "Copied 1 board" : "Copied \(copied) boards"
                    }
                }
                Button("Not Now", role: .cancel) {}
            } message: {
                Text("The boards on this iPhone are copied, with their images, into “\(library.folderName ?? "the folder")”. The originals stay on this iPhone.")
            }
            .alert("Couldn't use that folder", isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private func run(_ work: @escaping () async -> Void) {
        working = true
        Task {
            await work()
            localCount = library.localBoardCount()
            working = false
        }
    }

    private func switchTo(_ url: URL) {
        working = true
        Task {
            do {
                try await library.chooseFolder(url)
                localCount = library.localBoardCount()
                offerCopy = localCount > 0
            } catch {
                errorText = error.localizedDescription
            }
            working = false
        }
    }
}

// MARK: - Help

struct HelpView: View {
    let showsDone: Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section("Slap from Pinterest or Safari") {
                step(1, "Open a pin in the Pinterest app, or any page or image in Safari.")
                step(2, "Tap Share (in Pinterest: the share arrow, then More…).")
                step(3, "Pick **Binterez**. The first time, scroll the row of apps to the end, tap More and switch Binterez on.")
                step(4, "“Slapped” appears. Pick a different board there if you like.")
                step(5, "Open Binterez: the image is on the board, in full size.")
            }
            Section("Sync with your Mac through iCloud Drive") {
                step(1, "On the Mac: Binterez → Settings → Library → iCloud Drive. This creates a “Binterez” folder in iCloud Drive.")
                step(2, "On the iPhone: Settings (the gear) → Choose Library Folder… → iCloud Drive → open the same “Binterez” folder → Open.")
                step(3, "That's it. Both apps read and write the same files; changes travel as fast as iCloud Drive syncs. If the same board is edited on two devices at once, the latest save wins.")
            }
            Section("On the board") {
                tip("hand.draw", "Drag with one finger to move around, pinch to zoom.")
                tip("hand.tap", "Tap an item to select it, then drag it. Or press and hold to pick it up straight away.")
                tip("arrow.up.left.and.arrow.down.right.circle", "Drag the round handle to resize.")
                tip("rectangle.3.group", "Tidy lines everything up in four columns.")
                tip("plus", "Add photos, paste, write a note or add from a link.")
            }
            Section("About") {
                Text("Binterez keeps moodboards as plain files: one JSON file per board in “boards”, pictures in “images”. No account, no server.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Help")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if showsDone { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text("\(number)")
                .font(.footnote.weight(.bold))
                .foregroundStyle(.white)
                .frame(width: 22, height: 22)
                .background(Color.accentColor, in: Circle())
            Text(text)
        }
    }

    private func tip(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        Label { Text(text) } icon: { Image(systemName: symbol) }
    }
}

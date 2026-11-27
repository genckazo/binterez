// "Binterez" in the share sheet. Takes images, image files and web links
// (a Pinterest pin link is turned into the pin's image), writes them into the
// App Group Inbox and leaves. The app moves them into the library later; the
// extension itself never opens the library, to stay inside its memory budget.
import SwiftUI
import UIKit
import UniformTypeIdentifiers

final class ShareViewController: UIViewController {
    private let model = ShareModel()

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        let host = UIHostingController(rootView: ShareView(model: model) { [weak self] in self?.finish() })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)

        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        Task { @MainActor in
            await model.run(items)
            // Leave on our own unless the user is busy choosing a board, or something went wrong.
            guard case .done = model.phase else { return }
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            if !model.userTouched { finish() }
        }
    }

    private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }
}

@MainActor
final class ShareModel: ObservableObject {
    enum Phase: Equatable {
        case working(String)
        case done(Int)
        case failed(String)
    }

    @Published var phase = Phase.working("Slapping…")
    @Published var boards: [BoardRef] = []
    @Published var chosen: String? { didSet { if oldValue != chosen { rewriteSidecars() } } }
    var userTouched = false

    private var inbox: URL?
    private var saved: [InboxEntry] = []

    func run(_ items: [NSExtensionItem]) async {
        guard let inbox = AppGroup.inbox() else {
            phase = .failed("Binterez isn't set up for sharing in this build: the “\(AppGroup.id)” App Group is missing. Rebuild the app in Xcode with your team selected.")
            return
        }
        self.inbox = inbox
        let cache = BoardsCache.load()
        boards = cache.boards
        chosen = cache.current ?? cache.boards.first?.id

        let providers = items.flatMap { $0.attachments ?? [] }
        var links: [URL] = []
        for provider in providers {
            if let link = await Self.webLink(from: provider), !links.contains(link) { links.append(link) }
        }
        // Shared text sometimes carries the link ("Look at this pin https://pin.it/…").
        for item in items {
            if let text = item.attributedContentText?.string, let link = Importer.firstLink(in: text),
               !links.contains(link) {
                links.append(link)
            }
        }
        let page = links.first { !Importer.looksLikeImage($0) }

        // 1. Real image data or image files.
        for provider in providers {
            if let entry = await saveImage(from: provider, source: page?.absoluteString, into: inbox) {
                saved.append(entry)
            }
        }
        // 2. Otherwise links: an image address, or a page whose main image we look up.
        var lastError: String?
        if saved.isEmpty {
            for link in links {
                phase = .working(link.host.map { "Fetching from \($0)…" } ?? "Fetching…")
                do {
                    let found = try await Importer.resolve(link)
                    guard let info = ImageInfo(data: found.data) else { throw ImportError.notAnImage }
                    saved.append(try Inbox.add(found.data, ext: info.ext, source: found.source,
                                               board: chosen, in: inbox))
                } catch {
                    lastError = error.localizedDescription
                }
            }
        }

        if saved.isEmpty {
            phase = .failed(lastError ?? "There was no image in what you shared.")
            UINotificationFeedbackGenerator().notificationOccurred(.error)
        } else {
            phase = .done(saved.count)
            UINotificationFeedbackGenerator().notificationOccurred(.success)      // the slap
        }
    }

    /// The board can still be changed after the files are written: update the sidecars.
    private func rewriteSidecars() {
        guard let inbox, !saved.isEmpty else { return }
        for index in saved.indices {
            saved[index].board = chosen
            try? Inbox.write(saved[index], in: inbox)
        }
    }

    // MARK: Reading what was shared

    /// Copies an image attachment into the Inbox without decoding it.
    private func saveImage(from provider: NSItemProvider, source: String?, into inbox: URL) async -> InboxEntry? {
        let board = chosen
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let fromFile: InboxEntry? = await withCheckedContinuation { continuation in
                provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, _ in
                    // The file only exists inside this callback.
                    guard let url, let info = ImageInfo(url: url) else { return continuation.resume(returning: nil) }
                    continuation.resume(returning: try? Inbox.add(fileAt: url, ext: info.ext, source: source,
                                                                  board: board, in: inbox))
                }
            }
            if let fromFile { return fromFile }
            let data: Data? = await withCheckedContinuation { continuation in
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    continuation.resume(returning: data)
                }
            }
            if let data, let info = ImageInfo(data: data) {
                return try? Inbox.add(data, ext: info.ext, source: source, board: board, in: inbox)
            }
            return nil
        }
        // A file URL that points at an image (Files app).
        if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = await Self.url(from: provider, type: .fileURL), url.isFileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let info = ImageInfo(url: url), let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            return try? Inbox.add(data, ext: info.ext, source: source, board: board, in: inbox)
        }
        return nil
    }

    private static func webLink(from provider: NSItemProvider) async -> URL? {
        if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier),
           !provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
           let url = await url(from: provider, type: .url), Importer.isWebURL(url) {
            return url
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier),
           !provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
            let text: String? = await withCheckedContinuation { continuation in
                provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) { item, _ in
                    continuation.resume(returning: item as? String ?? (item as? NSAttributedString)?.string)
                }
            }
            return text.flatMap(Importer.firstLink(in:))
        }
        return nil
    }

    private static func url(from provider: NSItemProvider, type: UTType) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let data = item as? Data {
                    continuation.resume(returning: URL(dataRepresentation: data, relativeTo: nil))
                } else if let string = item as? String {
                    continuation.resume(returning: URL(string: string))
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}

struct ShareView: View {
    @ObservedObject var model: ShareModel
    let onDone: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            header
            if case .failed = model.phase {
                EmptyView()
            } else if !model.boards.isEmpty {
                boardChooser
            } else if case .done = model.phase {
                Text("It will be on your board the next time you open Binterez.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Spacer(minLength: 0)
            Button(action: onDone) {
                Text(doneTitle).font(.headline).frame(maxWidth: .infinity).padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(20)
        .padding(.top, 12)
        .tint(Color(red: 0.90, green: 0, blue: 0.14))
    }

    private var doneTitle: String {
        if case .working = model.phase { return "Cancel" }
        return "Done"
    }

    @ViewBuilder
    private var header: some View {
        switch model.phase {
        case .working(let text):
            VStack(spacing: 12) {
                ProgressView().controlSize(.large)
                Text(text).font(.headline)
            }
            .frame(minHeight: 96)
        case .done(let count):
            VStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 52)).foregroundStyle(.green)
                Text(count == 1 ? "Slapped" : "Slapped \(count) images").font(.title2.weight(.bold))
            }
            .frame(minHeight: 96)
        case .failed(let text):
            VStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 44)).foregroundStyle(.orange)
                Text("Couldn't slap that").font(.title3.weight(.bold))
                Text(text).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        }
    }

    private var boardChooser: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("BOARD").font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.leading, 4)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(model.boards) { board in
                        Button {
                            model.userTouched = true
                            model.chosen = board.id
                        } label: {
                            HStack {
                                Text(board.name).foregroundStyle(.primary).lineLimit(1)
                                Spacer()
                                if model.chosen == board.id {
                                    Image(systemName: "checkmark").fontWeight(.semibold)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 12)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        if board.id != model.boards.last?.id { Divider().padding(.leading, 14) }
                    }
                }
            }
            .frame(height: min(CGFloat(model.boards.count) * 46, 260))
            .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .simultaneousGesture(DragGesture(minimumDistance: 4).onChanged { _ in model.userTouched = true })
        }
    }
}

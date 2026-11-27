import AppKit
import AVFoundation

/// One thing on the board. The layer's bounds are the item's unrotated rect; rotation is its transform.
final class ItemLayer: CALayer {
    private let content = CALayer()
    private let label = CATextLayer()
    private let ring = CALayer()
    private var playerLayer: AVPlayerLayer?
    private var looper: AVPlayerLooper?
    private var loaded: String?

    override init() {
        super.init()
        content.contentsGravity = .resize
        label.isWrapped = true
        label.truncationMode = .none
        ring.zPosition = 10
        ring.isHidden = true
        addSublayer(content)
        addSublayer(label)
        addSublayer(ring)
    }

    override init(layer: Any) { super.init(layer: layer) }
    required init?(coder: NSCoder) { fatalError() }

    struct Look {
        var board: Board
        var scale: CGFloat
        var backing: CGFloat
        var selected: Bool
        var cropping: Bool
        var dimmed: Bool
        var ink: NSColor // text colour that reads on the board background
    }

    static func noteFont(_ item: Item) -> NSFont {
        .systemFont(ofSize: item.fontSize ?? 16, weight: item.color == nil ? .semibold : .regular)
    }

    static func notePadding(_ item: Item) -> CGFloat { item.color == nil ? 4 : 12 }

    static func noteHeight(_ item: Item, width: Double) -> Double {
        let pad = notePadding(item)
        let box = ((item.text ?? "") as NSString).boundingRect(
            with: CGSize(width: max(20, width - pad * 2), height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: noteFont(item)])
        return Double(ceil(box.height + pad * 2 + 6))
    }

    @MainActor func apply(_ item: Item, store: Store, look: Look) {
        bounds = CGRect(origin: .zero, size: item.rect.size)
        position = CGPoint(x: item.rect.midX, y: item.rect.midY)
        setAffineTransform(CGAffineTransform(rotationAngle: item.angle * .pi / 180))
        opacity = look.dimmed ? 0.12 : 1

        let accent = look.cropping ? NSColor.systemOrange : NSColor.controlAccentColor
        ring.frame = bounds
        ring.borderColor = accent.cgColor
        ring.borderWidth = 2 / look.scale
        ring.isHidden = !look.selected
        label.contentsScale = look.backing * max(1, look.scale)

        switch item.type {
        case .image, .video:
            masksToBounds = true
            cornerRadius = look.board.radius
            ring.cornerRadius = cornerRadius
            backgroundColor = NSColor.gray.withAlphaComponent(0.2).cgColor
            borderWidth = 0
            label.isHidden = true
            content.isHidden = false
            content.cornerRadius = 0
            content.backgroundColor = nil
            content.bounds = bounds
            content.position = CGPoint(x: bounds.midX, y: bounds.midY)
            content.setAffineTransform(CGAffineTransform(scaleX: item.flipH == true ? -1 : 1,
                                                         y: item.flipV == true ? -1 : 1))
            content.contentsRect = (item.crop ?? .full).rect
            loadMedia(item, store: store)
            playerLayer?.frame = bounds

        case .note:
            masksToBounds = false
            cornerRadius = 4
            ring.cornerRadius = 4
            borderWidth = 0
            let fill = NSColor(hex: item.color)
            backgroundColor = fill?.cgColor
            content.isHidden = true
            label.isHidden = false
            label.frame = bounds.insetBy(dx: Self.notePadding(item), dy: Self.notePadding(item))
            label.string = item.text ?? ""
            label.font = Self.noteFont(item)
            label.fontSize = item.fontSize ?? 16
            label.alignmentMode = .left
            label.foregroundColor = (fill?.readableText ?? look.ink).cgColor

        case .swatch:
            masksToBounds = false
            cornerRadius = 0
            ring.cornerRadius = 8
            backgroundColor = nil
            borderWidth = 0
            content.isHidden = false
            content.contents = nil
            content.setAffineTransform(.identity)
            content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: max(1, bounds.height - 22))
            content.backgroundColor = (NSColor(hex: item.color) ?? .gray).cgColor
            content.cornerRadius = 8
            label.isHidden = false
            label.frame = CGRect(x: 0, y: bounds.height - 18, width: bounds.width, height: 16)
            label.string = item.color ?? ""
            label.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .medium)
            label.fontSize = min(11, bounds.width / 6.2)
            label.alignmentMode = .center
            label.foregroundColor = look.ink.withAlphaComponent(0.75).cgColor

        case .frame:
            masksToBounds = false
            cornerRadius = 14
            ring.cornerRadius = 14
            let base = NSColor(hex: item.color) ?? look.ink
            backgroundColor = base.withAlphaComponent(0.06).cgColor
            borderColor = base.withAlphaComponent(0.3).cgColor
            borderWidth = 1.5 / look.scale
            content.isHidden = true
            label.isHidden = false
            label.frame = CGRect(x: 6, y: -24, width: max(40, bounds.width - 12), height: 20)
            label.string = item.text ?? ""
            label.font = NSFont.systemFont(ofSize: 14, weight: .semibold)
            label.fontSize = 14
            label.alignmentMode = .left
            label.foregroundColor = base.withAlphaComponent(0.8).cgColor
        }
    }

    @MainActor private func loadMedia(_ item: Item, store: Store) {
        let key = "\(item.file ?? "")|\(item.poster ?? "")"
        guard key != loaded else { return }
        loaded = key
        content.removeAnimation(forKey: "gif")
        playerLayer?.removeFromSuperlayer()
        playerLayer = nil
        looper = nil

        let still = item.type == .video ? item.poster : item.file
        if let still {
            let url = store.url(for: still)
            content.contents = ImageCache.image(for: url)
            if item.type == .image, let animation = ImageCache.animation(for: url) {
                let frames = CAKeyframeAnimation(keyPath: "contents")
                frames.values = animation.frames
                frames.calculationMode = .discrete
                frames.duration = animation.duration
                frames.repeatCount = .infinity
                content.add(frames, forKey: "gif")
            }
        }
        if item.type == .video, let file = item.file {
            let player = AVQueuePlayer()
            player.isMuted = true
            looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: store.url(for: file)))
            let layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspectFill
            layer.frame = bounds
            insertSublayer(layer, above: content)
            playerLayer = layer
            player.play()
        }
    }
}

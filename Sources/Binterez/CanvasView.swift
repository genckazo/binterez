import AppKit
import Combine
import SwiftUI

/// Free-form board: pan with scroll / drag on empty space, zoom with pinch or ⌘-scroll,
/// drag images to move, drag the corner knob to resize.
final class CanvasView: NSView, NSMenuItemValidation {
    static weak var current: CanvasView?

    private let store = Store.shared
    private let world = CALayer()
    private let selectionBox = CALayer()
    private let knob = CALayer()
    private var layers: [UUID: CALayer] = [:]
    private var bag = Set<AnyCancellable>()

    private var scale: CGFloat = 1
    private var offset = CGPoint(x: 40, y: 40)
    private var selected: UUID?
    private var shownBoard: UUID?
    private var needsFit = true

    private enum Mode {
        case idle
        case pan(startOffset: CGPoint, startPoint: CGPoint)
        case move(id: UUID, grab: CGPoint, rect: CGRect)
        case resize(id: UUID, rect: CGRect)
    }
    private var mode = Mode.idle

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        world.anchorPoint = .zero
        layer?.addSublayer(world)

        selectionBox.borderColor = NSColor.controlAccentColor.cgColor
        selectionBox.zPosition = 1_000_000
        selectionBox.isHidden = true
        world.addSublayer(selectionBox)

        knob.backgroundColor = NSColor.white.cgColor
        knob.borderColor = NSColor.controlAccentColor.cgColor
        knob.zPosition = 1_000_001
        knob.isHidden = true
        world.addSublayer(knob)

        registerForDraggedTypes([.fileURL, .URL, .html, .tiff, .png, .string])
        CanvasView.current = self

        store.changed
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.sync() }
            .store(in: &bag)
        store.slapped
            .receive(on: RunLoop.main)
            .sink { [weak self] id in self?.landed(id) }
            .store(in: &bag)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        applyColors()
        sync()
        window?.makeFirstResponder(self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    override func layout() {
        super.layout()
        if needsFit, bounds.width > 50 {
            needsFit = false
            fit()
        }
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private var boardColor: NSColor {
        isDark ? NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1)
               : NSColor(srgbRed: 0.95, green: 0.945, blue: 0.93, alpha: 1)
    }

    private func applyColors() {
        layer?.backgroundColor = boardColor.cgColor
    }

    // MARK: Coordinates

    private func toWorld(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - offset.x) / scale, y: (p.y - offset.y) / scale)
    }

    private func applyTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        world.position = offset
        world.transform = CATransform3DMakeScale(scale, scale, 1)
        CATransaction.commit()
        updateSelection()
    }

    private func zoom(by factor: CGFloat, around point: CGPoint) {
        let anchor = toWorld(point)
        scale = min(6, max(0.05, scale * factor))
        offset = CGPoint(x: point.x - anchor.x * scale, y: point.y - anchor.y * scale)
        applyTransform()
    }

    private var contentBounds: CGRect? {
        let items = store.current.items
        guard var box = items.first?.rect else { return nil }
        for item in items.dropFirst() { box = box.union(item.rect) }
        return box
    }

    func fit() {
        guard let box = contentBounds, bounds.width > 50 else {
            scale = 1
            offset = CGPoint(x: 40, y: 40)
            return applyTransform()
        }
        let pad: CGFloat = 36
        let fitScale = min((bounds.width - pad * 2) / box.width, (bounds.height - pad * 2) / box.height)
        scale = min(1, max(0.05, fitScale))
        offset = CGPoint(x: (bounds.width - box.width * scale) / 2 - box.minX * scale,
                         y: (bounds.height - box.height * scale) / 2 - box.minY * scale)
        applyTransform()
    }

    // MARK: Sync with the store

    private func sync() {
        let board = store.current
        if shownBoard != board.id {
            shownBoard = board.id
            selected = nil
            needsFit = true
            needsLayout = true
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var seen = Set<UUID>()
        for (index, item) in board.items.enumerated() {
            seen.insert(item.id)
            let layer = layers[item.id] ?? makeLayer(item)
            layer.frame = item.rect
            layer.zPosition = CGFloat(index)
        }
        for (id, layer) in layers where !seen.contains(id) {
            layer.removeFromSuperlayer()
            layers[id] = nil
        }
        if let selected, !seen.contains(selected) { self.selected = nil }
        CATransaction.commit()
        updateSelection()
    }

    private func makeLayer(_ item: Item) -> CALayer {
        let layer = CALayer()
        layer.contents = ImageCache.image(for: store.url(for: item))
        layer.contentsGravity = .resizeAspectFill
        layer.masksToBounds = true
        layer.cornerRadius = 6
        layer.backgroundColor = NSColor.gray.withAlphaComponent(0.25).cgColor
        world.addSublayer(layer)
        layers[item.id] = layer
        return layer
    }

    private func landed(_ id: UUID) {
        sync()
        guard let item = store.current.items.first(where: { $0.id == id }), let layer = layers[id] else { return }
        let visible = CGRect(origin: toWorld(.zero),
                             size: CGSize(width: bounds.width / scale, height: bounds.height / scale))
        if !visible.contains(item.rect) { fit() }

        let pop = CASpringAnimation(keyPath: "transform.scale")
        pop.fromValue = 1.35
        pop.toValue = 1
        pop.damping = 11
        pop.stiffness = 260
        pop.duration = pop.settlingDuration
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        fade.duration = 0.12
        layer.add(pop, forKey: "slap")
        layer.add(fade, forKey: "fade")
    }

    private func updateSelection() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if let selected, let layer = layers[selected] {
            let frame = layer.frame
            selectionBox.isHidden = false
            selectionBox.frame = frame.insetBy(dx: -2 / scale, dy: -2 / scale)
            selectionBox.borderWidth = 2 / scale
            selectionBox.cornerRadius = 6 + 2 / scale
            let size = 12 / scale
            knob.isHidden = false
            knob.frame = CGRect(x: frame.maxX - size / 2, y: frame.maxY - size / 2, width: size, height: size)
            knob.cornerRadius = size / 2
            knob.borderWidth = 2 / scale
        } else {
            selectionBox.isHidden = true
            knob.isHidden = true
        }
        CATransaction.commit()
    }

    private func item(at world: CGPoint) -> Item? {
        store.current.items.last { $0.rect.contains(world) }
    }

    private func setFrame(_ rect: CGRect, for id: UUID) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layers[id]?.frame = rect
        CATransaction.commit()
        updateSelection()
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let p = toWorld(point)

        if let selected, let item = store.current.items.first(where: { $0.id == selected }) {
            let reach = 12 / scale
            let corner = CGRect(x: item.rect.maxX - reach, y: item.rect.maxY - reach, width: reach * 2, height: reach * 2)
            if corner.contains(p) {
                mode = .resize(id: item.id, rect: item.rect)
                return
            }
        }
        if let hit = item(at: p) {
            if event.clickCount == 2, let source = hit.source, let url = URL(string: source) {
                NSWorkspace.shared.open(url)
                return
            }
            selected = hit.id
            store.bringToFront(hit.id)
            mode = .move(id: hit.id, grab: CGPoint(x: p.x - hit.x, y: p.y - hit.y), rect: hit.rect)
            sync()
        } else {
            selected = nil
            mode = .pan(startOffset: offset, startPoint: point)
            updateSelection()
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let p = toWorld(point)
        switch mode {
        case .idle:
            break
        case let .pan(startOffset, startPoint):
            offset = CGPoint(x: startOffset.x + point.x - startPoint.x, y: startOffset.y + point.y - startPoint.y)
            applyTransform()
        case let .move(id, grab, rect):
            let moved = CGRect(x: p.x - grab.x, y: p.y - grab.y, width: rect.width, height: rect.height)
            mode = .move(id: id, grab: grab, rect: moved)
            setFrame(moved, for: id)
        case let .resize(id, rect):
            let width = max(40, p.x - rect.minX)
            let sized = CGRect(x: rect.minX, y: rect.minY, width: width, height: width * rect.height / rect.width)
            mode = .resize(id: id, rect: sized)
            setFrame(sized, for: id)
        }
    }

    override func mouseUp(with event: NSEvent) {
        switch mode {
        case let .move(id, _, rect), let .resize(id, rect):
            store.setRect(rect, for: id)
        default:
            break
        }
        mode = .idle
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) {
            zoom(by: exp(event.scrollingDeltaY * 0.01), around: point)
        } else {
            let precise = event.hasPreciseScrollingDeltas ? 1.0 : 8.0
            offset.x += event.scrollingDeltaX * precise
            offset.y += event.scrollingDeltaY * precise
            applyTransform()
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = toWorld(convert(event.locationInWindow, from: nil))
        guard let hit = item(at: p) else { return nil }
        selected = hit.id
        updateSelection()
        let menu = NSMenu()
        if hit.source != nil {
            menu.addItem(withTitle: "Open Source Page", action: #selector(openSource), keyEquivalent: "")
        }
        menu.addItem(withTitle: "Copy Image", action: #selector(copy(_:)), keyEquivalent: "")
        menu.addItem(withTitle: "Show in Finder", action: #selector(reveal), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Delete", action: #selector(delete(_:)), keyEquivalent: "")
        menu.items.forEach { $0.target = self }
        return menu
    }

    // MARK: Keyboard and edit actions

    private var selectedItem: Item? {
        guard let selected else { return nil }
        return store.current.items.first { $0.id == selected }
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 51, 117: delete(nil)
        case 53: selected = nil; updateSelection()
        default: super.keyDown(with: event)
        }
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)), #selector(delete(_:)), #selector(reveal): return selected != nil
        case #selector(openSource): return selectedItem?.source != nil
        default: return true
        }
    }

    @objc func paste(_ sender: Any?) {
        let center = toWorld(CGPoint(x: bounds.midX, y: bounds.midY))
        if !Importer.importPasteboard(.general, center: center) { NSSound.beep() }
    }

    @objc func copy(_ sender: Any?) {
        guard let item = selectedItem, let image = NSImage(contentsOf: store.url(for: item)) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([image])
    }

    @objc func delete(_ sender: Any?) {
        guard let selected else { return }
        self.selected = nil
        store.deleteItem(selected)
    }

    @objc private func openSource() {
        if let source = selectedItem?.source, let url = URL(string: source) { NSWorkspace.shared.open(url) }
    }

    @objc private func reveal() {
        if let item = selectedItem { NSWorkspace.shared.activateFileViewerSelecting([store.url(for: item)]) }
    }

    // MARK: Drag and drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let point = toWorld(convert(sender.draggingLocation, from: nil))
        return Importer.importPasteboard(sender.draggingPasteboard, center: point)
    }

    // MARK: Export

    func export() {
        guard let box = contentBounds?.insetBy(dx: -40, dy: -40) else { return NSSound.beep() }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = "\(store.current.name).png"
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let factor = min(2, 8000 / max(box.width, box.height))
        let width = Int(box.width * factor), height = Int(box.height * factor)
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.setFillColor(boardColor.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.interpolationQuality = .high
        for item in store.current.items {
            guard let image = ImageCache.load(store.url(for: item), maxPixels: 4000) else { continue }
            let rect = CGRect(x: (item.x - box.minX) * factor,
                              y: (box.maxY - item.y - item.h) * factor,
                              width: item.w * factor, height: item.h * factor)
            context.saveGState()
            context.addPath(CGPath(roundedRect: rect, cornerWidth: 6 * factor, cornerHeight: 6 * factor, transform: nil))
            context.clip()
            context.draw(image, in: rect)
            context.restoreGState()
        }
        guard let output = context.makeImage(),
              let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, output, nil)
        CGImageDestinationFinalize(destination)
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> CanvasView { CanvasView() }
    func updateNSView(_ nsView: CanvasView, context: Context) {}
}

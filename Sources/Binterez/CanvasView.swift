import AppKit
import Combine
import SwiftUI

/// Free-form board. Scroll or pinch to move around, drag items, drag empty space to box-select.
final class CanvasView: NSView, NSMenuItemValidation, NSTextViewDelegate {
    static weak var current: CanvasView?

    private let store = Store.shared
    private let world = CALayer()
    private let knob = CALayer()
    private let guides = CAShapeLayer()
    private let marquee = CALayer()
    private var layers: [UUID: ItemLayer] = [:]
    private var bag = Set<AnyCancellable>()

    private var scale: CGFloat = 1
    private var offset = CGPoint(x: 40, y: 40)
    private(set) var selection = Set<UUID>()
    private var cropping: UUID?
    private var live: [UUID: Item] = [:] // uncommitted edits while dragging
    private var shownBoard: UUID?
    private var needsFit = true
    private var spaceDown = false
    private var editor: NSTextView?
    private var editing: UUID?

    private enum Mode {
        case idle
        case pan(startOffset: CGPoint, startPoint: CGPoint)
        case marquee(start: CGPoint, base: Set<UUID>)
        case move(start: CGPoint, originals: [UUID: Item])
        case resize(Item)
        case cropResize(Item)
        case cropPan(start: CGPoint, original: Item)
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

        knob.backgroundColor = NSColor.white.cgColor
        knob.zPosition = 1_000_002
        knob.isHidden = true
        world.addSublayer(knob)

        guides.strokeColor = NSColor.systemPink.cgColor
        guides.fillColor = nil
        guides.zPosition = 1_000_001
        world.addSublayer(guides)

        marquee.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.12).cgColor
        marquee.borderColor = NSColor.controlAccentColor.cgColor
        marquee.zPosition = 1_000_000
        marquee.isHidden = true
        world.addSublayer(marquee)

        registerForDraggedTypes([.fileURL, .URL, .html, .tiff, .png, .string])
        CanvasView.current = self

        store.changed
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.sync() }
            .store(in: &bag)
        store.slapped
            .receive(on: RunLoop.main)
            .sink { [weak self] ids in self?.landed(ids) }
            .store(in: &bag)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        sync()
        window?.makeFirstResponder(self)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        sync()
    }

    override func layout() {
        super.layout()
        if needsFit, bounds.width > 50 {
            needsFit = false
            fit()
        }
    }

    // MARK: Appearance

    private var isDark: Bool { effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua }

    static func defaultBackground(dark: Bool) -> NSColor {
        dark ? NSColor(srgbRed: 0.09, green: 0.09, blue: 0.10, alpha: 1)
             : NSColor(srgbRed: 0.95, green: 0.945, blue: 0.93, alpha: 1)
    }

    var boardColor: NSColor {
        NSColor(hex: store.current.background) ?? Self.defaultBackground(dark: isDark)
    }

    // MARK: Coordinates

    private func toWorld(_ p: CGPoint) -> CGPoint {
        CGPoint(x: (p.x - offset.x) / scale, y: (p.y - offset.y) / scale)
    }

    private func toView(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX * scale + offset.x, y: rect.minY * scale + offset.y,
               width: rect.width * scale, height: rect.height * scale)
    }

    var visibleCenter: CGPoint { toWorld(CGPoint(x: bounds.midX, y: bounds.midY)) }

    private func applyTransform() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        world.position = offset
        world.transform = CATransform3DMakeScale(scale, scale, 1)
        CATransaction.commit()
        sync()
        positionEditor()
    }

    private func zoom(by factor: CGFloat, around point: CGPoint) {
        let anchor = toWorld(point)
        scale = min(8, max(0.03, scale * factor))
        offset = CGPoint(x: point.x - anchor.x * scale, y: point.y - anchor.y * scale)
        applyTransform()
    }

    func fit() {
        guard let box = store.current.contentBounds, bounds.width > 50 else {
            scale = 1
            offset = CGPoint(x: 40, y: 40)
            return applyTransform()
        }
        let pad: CGFloat = 40
        let fitScale = min((bounds.width - pad * 2) / box.width, (bounds.height - pad * 2) / box.height)
        scale = min(1, max(0.03, fitScale))
        offset = CGPoint(x: (bounds.width - box.width * scale) / 2 - box.minX * scale,
                         y: (bounds.height - box.height * scale) / 2 - box.minY * scale)
        applyTransform()
    }

    // MARK: Drawing

    /// Board items with any in-progress drag applied.
    private var items: [Item] { store.current.items.map { live[$0.id] ?? $0 } }

    private func item(_ id: UUID) -> Item? { items.first { $0.id == id } }

    private var single: Item? { selection.count == 1 ? item(selection.first!) : nil }

    private func sync() {
        let board = store.current
        if shownBoard != board.id {
            shownBoard = board.id
            selection = []
            cropping = nil
            live = [:]
            endEditing(commit: false)
            needsFit = true
            needsLayout = true
        }
        let all = items
        let ids = Set(all.map(\.id))
        selection.formIntersection(ids)
        if let cropping, !ids.contains(cropping) { self.cropping = nil }

        let background = boardColor
        let query = store.search.trimmingCharacters(in: .whitespaces)
        let backing = window?.backingScaleFactor ?? 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.backgroundColor = background.cgColor
        for (index, item) in all.enumerated() {
            let layer = layers[item.id] ?? {
                let fresh = ItemLayer()
                world.addSublayer(fresh)
                layers[item.id] = fresh
                return fresh
            }()
            layer.zPosition = CGFloat(index)
            layer.apply(item, store: store, look: .init(
                board: board, scale: scale, backing: backing,
                selected: selection.contains(item.id), cropping: cropping == item.id,
                dimmed: !query.isEmpty && !item.matches(query), ink: background.readableText))
            layer.isHidden = editing == item.id && item.type == .note
        }
        for (id, layer) in layers where !ids.contains(id) {
            layer.removeFromSuperlayer()
            layers[id] = nil
        }
        if let item = single {
            let corner = Self.rotate(CGPoint(x: item.w / 2, y: item.h / 2), by: item.angle)
            let size = 12 / scale
            knob.isHidden = false
            knob.frame = CGRect(x: item.rect.midX + corner.x - size / 2, y: item.rect.midY + corner.y - size / 2,
                                width: size, height: size)
            knob.cornerRadius = size / 2
            knob.borderWidth = 2 / scale
            knob.borderColor = (cropping == item.id ? NSColor.systemOrange : NSColor.controlAccentColor).cgColor
        } else {
            knob.isHidden = true
        }
        CATransaction.commit()
    }

    private static func rotate(_ p: CGPoint, by degrees: Double) -> CGPoint {
        let r = degrees * .pi / 180
        return CGPoint(x: p.x * cos(r) - p.y * sin(r), y: p.x * sin(r) + p.y * cos(r))
    }

    private func landed(_ ids: [UUID]) {
        sync()
        let all = items.filter { ids.contains($0.id) }
        guard !all.isEmpty else { return }
        let visible = CGRect(origin: toWorld(.zero), size: CGSize(width: bounds.width / scale, height: bounds.height / scale))
        if all.contains(where: { !visible.contains($0.bounds) }) { fit() }
        for item in all {
            guard let layer = layers[item.id] else { continue }
            let pop = CASpringAnimation(keyPath: "transform.scale")
            pop.fromValue = 1.3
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
    }

    // MARK: Hit testing

    private func hit(_ p: CGPoint) -> Item? {
        items.last { item in
            guard item.contains(p) else { return false }
            guard item.type == .frame else { return true }
            // Sections are grabbed by their title bar or edge, so you can box-select inside them.
            let edge = 10 / scale
            return !item.rect.insetBy(dx: edge, dy: edge).contains(p)
        } ?? items.last { $0.type == .frame && CGRect(x: $0.x, y: $0.y - 26, width: $0.w, height: 26).contains(p) }
    }

    private func onKnob(_ p: CGPoint) -> Bool {
        guard !knob.isHidden else { return false }
        return hypot(p.x - knob.frame.midX, p.y - knob.frame.midY) < 11 / scale
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        endEditing(commit: true)
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let p = toWorld(point)

        if spaceDown {
            mode = .pan(startOffset: offset, startPoint: point)
            return
        }
        if let id = cropping, let target = item(id) {
            if onKnob(p) { mode = .cropResize(target); return }
            if target.contains(p) { mode = .cropPan(start: p, original: target); return }
            cropping = nil
        }
        if let target = single, onKnob(p) {
            mode = .resize(target)
            return
        }
        guard let target = hit(p) else {
            let base = event.modifierFlags.contains(.shift) ? selection : []
            selection = base
            mode = .marquee(start: p, base: base)
            return sync()
        }
        if event.modifierFlags.contains(.shift) {
            selection.formSymmetricDifference([target.id])
            return sync()
        }
        if event.clickCount == 2 {
            selection = [target.id]
            sync()
            return activate(target)
        }
        if !selection.contains(target.id) { selection = [target.id] }

        // Dragging a section carries along whatever sits inside it.
        var moving = selection
        for frame in items where selection.contains(frame.id) && frame.type == .frame {
            for other in items where frame.rect.contains(CGPoint(x: other.bounds.midX, y: other.bounds.midY)) {
                moving.insert(other.id)
            }
        }
        mode = .move(start: p, originals: Dictionary(uniqueKeysWithValues: items.filter { moving.contains($0.id) }.map { ($0.id, $0) }))
        sync()
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let p = toWorld(point)
        switch mode {
        case .idle:
            return
        case let .pan(startOffset, startPoint):
            offset = CGPoint(x: startOffset.x + point.x - startPoint.x, y: startOffset.y + point.y - startPoint.y)
            return applyTransform()
        case let .marquee(start, base):
            let box = CGRect(x: min(start.x, p.x), y: min(start.y, p.y), width: abs(p.x - start.x), height: abs(p.y - start.y))
            selection = base.union(items.filter {
                $0.type == .frame ? box.contains($0.rect) : box.intersects($0.bounds)
            }.map(\.id))
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            marquee.isHidden = false
            marquee.frame = box
            marquee.borderWidth = 1 / scale
            CATransaction.commit()
        case let .move(start, originals):
            var delta = CGPoint(x: p.x - start.x, y: p.y - start.y)
            if event.modifierFlags.contains(.command) {
                showGuides([])
            } else {
                delta = snap(delta, originals: originals)
            }
            for (id, original) in originals {
                var moved = original
                moved.x += delta.x
                moved.y += delta.y
                live[id] = moved
            }
        case let .resize(original):
            live[original.id] = resized(original, to: p)
        case let .cropResize(original):
            live[original.id] = cropResized(original, to: p)
        case let .cropPan(start, original):
            live[original.id] = cropPanned(original, by: CGPoint(x: p.x - start.x, y: p.y - start.y))
        }
        sync()
    }

    override func mouseUp(with event: NSEvent) {
        mode = .idle
        showGuides([])
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        marquee.isHidden = true
        CATransaction.commit()
        guard !live.isEmpty else { return }
        let edits = live
        live = [:]
        store.edit { board in
            for index in board.items.indices {
                if let edited = edits[board.items[index].id] {
                    board.items[index].rect = edited.rect
                    board.items[index].crop = edited.crop
                }
            }
        }
    }

    private func resized(_ original: Item, to p: CGPoint) -> Item {
        var item = original
        var width: Double, height: Double
        if original.angle == 0 {
            width = max(30, p.x - original.x)
            height = max(30, p.y - original.y)
        } else {
            let local = Self.rotate(CGPoint(x: p.x - original.rect.midX, y: p.y - original.rect.midY), by: -original.angle)
            width = max(30, abs(local.x) * 2)
            height = max(30, abs(local.y) * 2)
        }
        switch original.type {
        case .image, .video, .swatch: height = width * original.h / original.w
        case .note: height = ItemLayer.noteHeight(original, width: width)
        case .frame: break
        }
        if original.angle == 0 {
            item.w = width
            item.h = height
        } else {
            item.rect = CGRect(x: original.rect.midX - width / 2, y: original.rect.midY - height / 2, width: width, height: height)
        }
        return item
    }

    // Cropping keeps the picture at the same size and changes how much of it shows.
    private func cropResized(_ original: Item, to p: CGPoint) -> Item {
        var item = original
        let crop = original.crop ?? .full
        let fullW = original.w / crop.w, fullH = original.h / crop.h
        let flipH = original.flipH == true, flipV = original.flipV == true
        let maxW = fullW * (flipH ? crop.x + crop.w : 1 - crop.x)
        let maxH = fullH * (flipV ? crop.y + crop.h : 1 - crop.y)
        let width = min(maxW, max(24, p.x - original.x)), height = min(maxH, max(24, p.y - original.y))
        var next = crop
        next.w = width / fullW
        next.h = height / fullH
        if flipH { next.x = crop.x + crop.w - next.w }
        if flipV { next.y = crop.y + crop.h - next.h }
        item.crop = next
        item.w = width
        item.h = height
        return item
    }

    private func cropPanned(_ original: Item, by delta: CGPoint) -> Item {
        var item = original
        var crop = original.crop ?? .full
        let fullW = original.w / crop.w, fullH = original.h / crop.h
        let dx = (original.flipH == true ? delta.x : -delta.x) / fullW
        let dy = (original.flipV == true ? delta.y : -delta.y) / fullH
        crop.x = min(1 - crop.w, max(0, crop.x + dx))
        crop.y = min(1 - crop.h, max(0, crop.y + dy))
        item.crop = crop
        return item
    }

    /// Nudges a drag so edges and centres line up with other items, and draws the guide lines.
    private func snap(_ delta: CGPoint, originals: [UUID: Item]) -> CGPoint {
        guard var box = originals.values.first?.bounds else { return delta }
        for item in originals.values { box = box.union(item.bounds) }
        box = box.offsetBy(dx: delta.x, dy: delta.y)
        let others = items.filter { originals[$0.id] == nil }.map(\.bounds)
        let reach = 6 / scale
        var best = (dx: reach, dy: reach)
        var result = delta
        var lines: [(CGPoint, CGPoint)] = []
        var vertical: (CGPoint, CGPoint)?, horizontal: (CGPoint, CGPoint)?
        for other in others {
            for mine in [box.minX, box.midX, box.maxX] {
                for theirs in [other.minX, other.midX, other.maxX] where abs(theirs - mine) < best.dx {
                    best.dx = abs(theirs - mine)
                    result.x = delta.x + theirs - mine
                    vertical = (CGPoint(x: theirs, y: min(box.minY, other.minY)), CGPoint(x: theirs, y: max(box.maxY, other.maxY)))
                }
            }
            for mine in [box.minY, box.midY, box.maxY] {
                for theirs in [other.minY, other.midY, other.maxY] where abs(theirs - mine) < best.dy {
                    best.dy = abs(theirs - mine)
                    result.y = delta.y + theirs - mine
                    horizontal = (CGPoint(x: min(box.minX, other.minX), y: theirs), CGPoint(x: max(box.maxX, other.maxX), y: theirs))
                }
            }
        }
        if let vertical { lines.append(vertical) }
        if let horizontal { lines.append(horizontal) }
        showGuides(lines)
        return result
    }

    private func showGuides(_ lines: [(CGPoint, CGPoint)]) {
        let path = CGMutablePath()
        for (from, to) in lines {
            path.move(to: from)
            path.addLine(to: to)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        guides.lineWidth = 1 / scale
        guides.path = path
        CATransaction.commit()
    }

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if event.modifierFlags.contains(.command) {
            zoom(by: exp(event.scrollingDeltaY * 0.01), around: point)
        } else {
            let precise = event.hasPreciseScrollingDeltas ? 1.0 : 8.0
            let swap = event.modifierFlags.contains(.shift) && !event.hasPreciseScrollingDeltas
            offset.x += (swap ? event.scrollingDeltaY : event.scrollingDeltaX) * precise
            offset.y += (swap ? 0 : event.scrollingDeltaY) * precise
            applyTransform()
        }
    }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    // MARK: Text editing

    private func activate(_ item: Item) {
        switch item.type {
        case .note, .frame:
            beginEditing(item)
        case .swatch:
            copy(nil)
        case .image, .video:
            if let source = item.source, let url = URL(string: source) { NSWorkspace.shared.open(url) }
        }
    }

    private func beginEditing(_ item: Item) {
        let view = NSTextView()
        view.isRichText = false
        view.delegate = self
        view.string = item.text ?? ""
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.drawsBackground = true
        view.backgroundColor = NSColor(hex: item.type == .note ? item.color : nil) ?? boardColor
        view.textColor = view.backgroundColor.readableText
        view.insertionPointColor = view.textColor ?? .labelColor
        addSubview(view)
        editor = view
        editing = item.id
        positionEditor()
        sync()
        window?.makeFirstResponder(view)
        view.selectAll(nil)
    }

    private func positionEditor() {
        guard let editor, let id = editing, let item = item(id) else { return }
        if item.type == .frame {
            editor.font = .systemFont(ofSize: 14 * scale, weight: .semibold)
            editor.frame = toView(CGRect(x: item.x + 6, y: item.y - 24, width: max(120, item.w - 12), height: 20))
        } else {
            let pad = ItemLayer.notePadding(item)
            let font = ItemLayer.noteFont(item)
            editor.font = NSFont(descriptor: font.fontDescriptor, size: font.pointSize * scale)
            editor.frame = toView(item.rect.insetBy(dx: pad, dy: pad))
        }
    }

    private func endEditing(commit: Bool) {
        guard let editor, let id = editing else { return }
        let text = editor.string
        self.editor = nil
        editing = nil
        editor.removeFromSuperview()
        if commit {
            store.edit { board in
                guard let index = board.items.firstIndex(where: { $0.id == id }) else { return }
                board.items[index].text = text
                if board.items[index].type == .note {
                    board.items[index].h = ItemLayer.noteHeight(board.items[index], width: board.items[index].w)
                }
            }
        }
        window?.makeFirstResponder(self)
        sync()
    }

    func textDidEndEditing(_ notification: Notification) {
        endEditing(commit: true)
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) {
            endEditing(commit: true)
            return true
        }
        return false
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let step: Double = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 51, 117: delete(nil)
        case 53:
            if cropping != nil { cropping = nil } else { selection = [] }
            sync()
        case 36, 76:
            if cropping != nil { cropping = nil; sync() } else if let item = single { activate(item) }
        case 49: spaceDown = true
        case 123: nudge(-step, 0)
        case 124: nudge(step, 0)
        case 125: nudge(0, step)
        case 126: nudge(0, -step)
        default:
            guard !event.modifierFlags.contains(.command) else { return super.keyDown(with: event) }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": toggleCrop()
            case "r": rotate(by: event.modifierFlags.contains(.shift) ? -90 : 90)
            case "[": rotate(by: -5)
            case "]": rotate(by: 5)
            case "h": flip(horizontal: true)
            case "v": flip(horizontal: false)
            case "t": addNote(sticky: false)
            case "n": addNote(sticky: true)
            case "f": addFrame()
            default: super.keyDown(with: event)
            }
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceDown = false }
    }

    // MARK: Actions

    private func update(_ body: (inout Item) -> Void) {
        let ids = selection
        guard !ids.isEmpty else { return NSSound.beep() }
        store.edit { board in
            for index in board.items.indices where ids.contains(board.items[index].id) { body(&board.items[index]) }
        }
    }

    private func nudge(_ dx: Double, _ dy: Double) {
        update { $0.x += dx; $0.y += dy }
    }

    func rotate(by degrees: Double) {
        update { item in
            let angle = (item.angle + degrees).truncatingRemainder(dividingBy: 360)
            item.rotation = angle == 0 ? nil : angle
        }
    }

    func flip(horizontal: Bool) {
        update { item in
            guard item.type == .image else { return }
            if horizontal { item.flipH = item.flipH == true ? nil : true } else { item.flipV = item.flipV == true ? nil : true }
        }
    }

    func toggleCrop() {
        if cropping != nil {
            cropping = nil
        } else if let item = single, item.type == .image, item.angle == 0 {
            cropping = item.id
        } else {
            NSSound.beep() // one unrotated image at a time
        }
        sync()
    }

    @objc func resetCrop() {
        update { item in
            guard let crop = item.crop else { return }
            item.w /= crop.w
            item.h /= crop.h
            item.crop = nil
        }
    }

    func addNote(sticky: Bool) {
        if let id = store.addNote(sticky: sticky, center: visibleCenter) {
            selection = [id]
            sync()
            if let item = item(id) { beginEditing(item) }
        }
    }

    func addFrame() {
        let chosen = items.filter { selection.contains($0.id) }
        var around: CGRect?
        if var box = chosen.first?.bounds {
            for item in chosen { box = box.union(item.bounds) }
            around = box
        }
        if let id = store.addFrame(around: around, center: visibleCenter) {
            selection = [id]
            sync()
        }
    }

    /// Pulls the main colours out of the selected pictures (or the whole board) and adds them as swatches.
    func extractPalette() {
        let chosen = items.filter { $0.isMedia && (selection.isEmpty || selection.contains($0.id)) }
        let images = chosen.compactMap { item -> CGImage? in
            guard let file = item.type == .video ? item.poster : item.file else { return nil }
            return ImageCache.image(for: store.url(for: file))
        }
        let colors = Palette.colors(from: images, count: 5)
        guard !colors.isEmpty, var box = chosen.first?.bounds else { return NSSound.beep() }
        for item in chosen { box = box.union(item.bounds) }
        selection = Set(store.addSwatches(colors, below: box))
        sync()
    }

    @objc func bringToFront() { reorder(front: true) }
    @objc func sendToBack() { reorder(front: false) }

    private func reorder(front: Bool) {
        let ids = selection
        store.edit { board in
            let chosen = board.items.filter { ids.contains($0.id) }
            board.items.removeAll { ids.contains($0.id) }
            if front { board.items.append(contentsOf: chosen) } else { board.items.insert(contentsOf: chosen, at: 0) }
        }
    }

    @objc func duplicate() {
        let ids = selection
        var copies: [Item] = []
        store.edit { board in
            for item in board.items where ids.contains(item.id) {
                var copy = item
                copy.id = UUID()
                copy.x += 24
                copy.y += 24
                copies.append(copy)
            }
            board.items.append(contentsOf: copies)
        }
        selection = Set(copies.map(\.id))
        sync()
    }

    @objc func editTags() {
        let chosen = items.filter { selection.contains($0.id) }
        guard !chosen.isEmpty else { return NSSound.beep() }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = Array(Set(chosen.flatMap { $0.tags ?? [] })).sorted().joined(separator: ", ")
        field.placeholderString = "warm, wood, kitchen"
        let alert = NSAlert()
        alert.messageText = chosen.count == 1 ? "Tags" : "Tags for \(chosen.count) items"
        alert.informativeText = "Separate tags with commas. Search the board to find them again."
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        let tags = field.stringValue.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        update { $0.tags = tags.isEmpty ? nil : tags }
    }

    @objc private func setNoteColor(_ sender: NSMenuItem) {
        let hex = sender.representedObject as? String
        update { item in
            guard item.type == .note || item.type == .frame else { return }
            item.color = hex
            if item.type == .note { item.h = ItemLayer.noteHeight(item, width: item.w) }
        }
    }

    @objc func biggerText() { resizeText(1.25) }
    @objc func smallerText() { resizeText(0.8) }

    private func resizeText(_ factor: Double) {
        update { item in
            guard item.type == .note else { return }
            item.fontSize = min(200, max(8, ((item.fontSize ?? 16) * factor).rounded()))
            item.h = ItemLayer.noteHeight(item, width: item.w)
        }
    }

    override func selectAll(_ sender: Any?) {
        selection = Set(items.map(\.id))
        sync()
    }

    @objc func paste(_ sender: Any?) {
        if !Importer.importPasteboard(.general, center: visibleCenter) { NSSound.beep() }
    }

    @objc func copy(_ sender: Any?) {
        guard let item = items.first(where: { selection.contains($0.id) }) else { return }
        let board = NSPasteboard.general
        board.clearContents()
        switch item.type {
        case .image, .video:
            let file = item.type == .video ? item.poster : item.file
            if let file, let image = NSImage(contentsOf: store.url(for: file)) { board.writeObjects([image]) }
        case .swatch:
            board.setString(item.color ?? "", forType: .string)
        case .note, .frame:
            board.setString(item.text ?? "", forType: .string)
        }
    }

    @objc func delete(_ sender: Any?) {
        let ids = selection
        guard !ids.isEmpty else { return }
        selection = []
        cropping = nil
        store.edit { $0.items.removeAll { ids.contains($0.id) } }
    }

    @objc private func openSource() {
        if let source = single?.source, let url = URL(string: source) { NSWorkspace.shared.open(url) }
    }

    @objc private func reveal() {
        let urls = items.filter { selection.contains($0.id) }.compactMap { $0.file }.map { store.url(for: $0) }
        if !urls.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(urls) }
    }

    @objc private func menuCrop() { toggleCrop() }
    @objc private func menuRotateRight() { rotate(by: 90) }
    @objc private func menuRotateLeft() { rotate(by: -90) }
    @objc private func menuFlipH() { flip(horizontal: true) }
    @objc private func menuFlipV() { flip(horizontal: false) }
    @objc private func menuPalette() { extractPalette() }
    @objc private func menuAddText() { addNote(sticky: false) }
    @objc private func menuAddNote() { addNote(sticky: true) }
    @objc private func menuAddFrame() { addFrame() }

    @objc private func openStoreLink(_ sender: NSMenuItem) {
        guard let link = sender.representedObject as? String, let url = StoreIngest.webURL(link) else { return }
        NSWorkspace.shared.open(url)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        endEditing(commit: true)
        let p = toWorld(convert(event.locationInWindow, from: nil))
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            entry.target = self
        }
        guard let target = hit(p) else {
            add("Add Text", #selector(menuAddText))
            add("Add Sticky Note", #selector(menuAddNote))
            add("Add Section", #selector(menuAddFrame))
            menu.addItem(.separator())
            add("Paste", #selector(paste(_:)))
            add("Extract Board Palette", #selector(menuPalette))
            return menu
        }
        if !selection.contains(target.id) { selection = [target.id] }
        sync()
        let chosen = items.filter { selection.contains($0.id) }
        let onlyImages = chosen.allSatisfy { $0.type == .image }
        let hasMedia = chosen.contains(where: \.isMedia)

        if selection.count == 1, target.source != nil { add("Open Source Page", #selector(openSource)) }
        if let pin = store.current.items.first(where: { $0.id == target.id }), let links = pin.storeLinks {
            for (title, url) in [
                ("Open Cheapest Supplier", links.cheapestSupplierUrl),
                ("Open Live Storefront Product", links.storefrontProductUrl),
            ] {
                if let url = StoreIngest.webURL(url) {
                    let entry = menu.addItem(withTitle: title, action: #selector(openStoreLink(_:)), keyEquivalent: "")
                    entry.target = self
                    entry.representedObject = url.absoluteString
                    entry.toolTip = url.absoluteString
                }
            }
        }
        add(target.type == .swatch ? "Copy Hex Code" : target.isMedia ? "Copy Image" : "Copy Text", #selector(copy(_:)))
        if selection.count == 1, target.type == .image {
            add(cropping == nil ? "Crop" : "Finish Cropping", #selector(menuCrop))
            if target.crop != nil { add("Reset Crop", #selector(resetCrop)) }
        }
        if hasMedia || chosen.contains(where: { $0.type == .note }) {
            add("Rotate Right", #selector(menuRotateRight))
            add("Rotate Left", #selector(menuRotateLeft))
        }
        if onlyImages {
            add("Flip Horizontal", #selector(menuFlipH))
            add("Flip Vertical", #selector(menuFlipV))
        }
        if hasMedia { add("Extract Palette", #selector(menuPalette)) }
        if chosen.contains(where: { $0.type == .note || $0.type == .frame }) {
            let colors = NSMenu()
            for (name, hex) in [("Yellow", "#FFE680"), ("Pink", "#FFC2D1"), ("Blue", "#BFE0FF"), ("Green", "#C8EBC0"),
                                ("Charcoal", "#2B2B2E"), ("None", nil)] as [(String, String?)] {
                let entry = colors.addItem(withTitle: name, action: #selector(setNoteColor(_:)), keyEquivalent: "")
                entry.target = self
                entry.representedObject = hex
            }
            let parent = menu.addItem(withTitle: "Colour", action: nil, keyEquivalent: "")
            menu.setSubmenu(colors, for: parent)
            if chosen.contains(where: { $0.type == .note }) {
                add("Bigger Text", #selector(biggerText))
                add("Smaller Text", #selector(smallerText))
            }
        }
        menu.addItem(.separator())
        add("Tags…", #selector(editTags))
        if selection.count > 1 { add("Group into Section", #selector(menuAddFrame)) }
        add("Bring to Front", #selector(bringToFront))
        add("Send to Back", #selector(sendToBack))
        add("Duplicate", #selector(duplicate))
        if hasMedia { add("Show in Finder", #selector(reveal)) }
        menu.addItem(.separator())
        add("Delete", #selector(delete(_:)))
        return menu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copy(_:)), #selector(delete(_:)): return !selection.isEmpty
        default: return true
        }
    }

    // MARK: Drag and drop

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let point = toWorld(convert(sender.draggingLocation, from: nil))
        return Importer.importPasteboard(sender.draggingPasteboard, center: point)
    }
}

struct CanvasRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> CanvasView { CanvasView() }
    func updateNSView(_ nsView: CanvasView, context: Context) {}
}

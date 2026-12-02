import Carbon.HIToolbox
import ServiceManagement
import SwiftUI

@main
struct BinterezApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store.shared

    private var canvas: CanvasView? { CanvasView.current }

    var body: some Scene {
        Window("Binterez", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 620, minHeight: 400)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updater.check(silent: false) }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Board") { store.addBoard() }.keyboardShortcut("n")
                Divider()
                Button("Export…") { NotificationCenter.default.post(name: .showExport, object: nil) }
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Copy Board as Image") { Exporter.copyToClipboard() }
                    .keyboardShortcut("c", modifiers: [.command, .shift])
                Divider()
                Button("Share Board File…") { BoardFile.share() }
                Button("Import Board File…") { BoardFile.pickAndImport() }
            }
            CommandGroup(replacing: .undoRedo) {
                Button("Undo") { store.undo() }.keyboardShortcut("z")
                Button("Redo") { store.redo() }.keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(after: .pasteboard) {
                Button("Duplicate") { canvas?.duplicate() }.keyboardShortcut("d")
            }
            CommandGroup(after: .toolbar) {
                Button("Zoom to Fit") { canvas?.fit() }.keyboardShortcut("0")
                Button("Tidy Up") { store.edit { Layout.tidy(&$0) }; canvas?.fit() }
                    .keyboardShortcut("t", modifiers: [.command, .option])
            }
            CommandMenu("Insert") {
                Button("Text") { canvas?.addNote(sticky: false) }
                Button("Sticky Note") { canvas?.addNote(sticky: true) }
                Button("Section") { canvas?.addFrame() }
                Divider()
                Button("Screenshot…") { Importer.slapScreenshot() }
            }
            CommandMenu("Arrange") {
                Button("Bring to Front") { canvas?.bringToFront() }.keyboardShortcut("]")
                Button("Send to Back") { canvas?.sendToBack() }.keyboardShortcut("[")
                Divider()
                Button("Rotate Right") { canvas?.rotate(by: 90) }.keyboardShortcut("r")
                Button("Rotate Left") { canvas?.rotate(by: -90) }.keyboardShortcut("r", modifiers: [.command, .shift])
                Button("Flip Horizontal") { canvas?.flip(horizontal: true) }
                Button("Flip Vertical") { canvas?.flip(horizontal: false) }
                Button("Crop") { canvas?.toggleCrop() }.keyboardShortcut("k")
                Divider()
                Button("Extract Palette") { canvas?.extractPalette() }.keyboardShortcut("p")
                Button("Tags…") { canvas?.editTags() }.keyboardShortcut("t")
                Button("Bigger Text") { canvas?.biggerText() }.keyboardShortcut("+")
                Button("Smaller Text") { canvas?.smallerText() }.keyboardShortcut("-")
            }
        }

        Settings {
            SettingsView().environmentObject(store)
        }
    }
}

extension Notification.Name {
    static let showExport = Notification.Name("binterez.showExport")
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let server = SlapServer()
    private var statusItem: NSStatusItem?
    private var defaultsObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        UserDefaults.standard.register(defaults: ["slapSound": true, "menuBarIcon": true, "dockIcon": true, "autoUpdate": true])
        applyPresence()
        server.start()
        HotKeys.registerAll()
        defaultsObserver = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.applyPresence() }
        if UserDefaults.standard.bool(forKey: "autoUpdate") { Updater.check(silent: true) }
        SelfTest.runIfRequested()
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Store.shared.saveNow() }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { Self.showBoard() }
        return true
    }

    /// Dock icon and menu-bar icon follow Settings. With the Dock icon off the app lives in the menu bar.
    private func applyPresence() {
        let defaults = UserDefaults.standard
        let wantsMenuBar = defaults.bool(forKey: "menuBarIcon") || !defaults.bool(forKey: "dockIcon")
        let policy: NSApplication.ActivationPolicy = defaults.bool(forKey: "dockIcon") ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
        if wantsMenuBar, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = NSImage(systemSymbolName: "rectangle.3.group.fill", accessibilityDescription: "Binterez")
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            statusItem = item
        } else if !wantsMenuBar, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    static func showBoard() {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.contains("main") == true }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        MainActor.assumeIsolated {
            menu.removeAllItems()
            func add(_ title: String, _ action: Selector, _ represented: Any? = nil) -> NSMenuItem {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.target = self
                item.representedObject = represented
                return item
            }
            _ = add("Show Binterez", #selector(menuShow))
            menu.addItem(.separator())
            _ = add("Slap Clipboard", #selector(menuClipboard))
            _ = add("Slap Screenshot…", #selector(menuScreenshot))
            menu.addItem(.separator())
            let header = menu.addItem(withTitle: "Slap to", action: nil, keyEquivalent: "")
            header.isEnabled = false
            for board in Store.shared.boards {
                let item = add(board.name, #selector(menuBoard(_:)), board.id)
                item.state = board.id == Store.shared.currentID ? .on : .off
                item.indentationLevel = 1
            }
            menu.addItem(.separator())
            _ = add("Quit Binterez", #selector(menuQuit))
        }
    }

    @objc private func menuShow() { Self.showBoard() }
    @objc private func menuClipboard() { MainActor.assumeIsolated { if !Importer.importPasteboard(.general) { NSSound.beep() } } }
    @objc private func menuScreenshot() { MainActor.assumeIsolated { Importer.slapScreenshot() } }
    @objc private func menuQuit() { NSApp.terminate(nil) }
    @objc private func menuBoard(_ sender: NSMenuItem) {
        MainActor.assumeIsolated {
            if let id = sender.representedObject as? UUID { Store.shared.currentID = id }
        }
    }
}

// MARK: - Global shortcuts

struct Shortcut: Codable, Equatable {
    var key: UInt32
    var modifiers: UInt32 // Carbon flags
    var label: String
}

enum HotAction: String, CaseIterable, Identifiable {
    case toggle, clipboard, screenshot
    var id: String { rawValue }

    var title: String {
        switch self {
        case .toggle: return "Show or hide the board"
        case .clipboard: return "Slap the clipboard"
        case .screenshot: return "Slap a screenshot"
        }
    }

    var fallback: Shortcut {
        let mods = UInt32(controlKey | optionKey)
        switch self {
        case .toggle: return Shortcut(key: UInt32(kVK_ANSI_B), modifiers: mods, label: "⌃⌥B")
        case .clipboard: return Shortcut(key: UInt32(kVK_ANSI_V), modifiers: mods, label: "⌃⌥V")
        case .screenshot: return Shortcut(key: UInt32(kVK_ANSI_X), modifiers: mods, label: "⌃⌥X")
        }
    }

    /// nil means the user cleared it.
    var shortcut: Shortcut? {
        get {
            guard let data = UserDefaults.standard.data(forKey: "hotkey.\(rawValue)") else { return fallback }
            return try? JSONDecoder().decode(Shortcut?.self, from: data)
        }
        nonmutating set {
            UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "hotkey.\(rawValue)")
            HotKeys.registerAll()
        }
    }

    @MainActor
    func perform() {
        switch self {
        case .toggle:
            if NSApp.isActive, NSApp.windows.contains(where: { $0.isVisible && $0.canBecomeMain }) {
                NSApp.hide(nil)
            } else {
                AppDelegate.showBoard()
            }
        case .clipboard:
            if !Importer.importPasteboard(.general) { NSSound.beep() }
        case .screenshot:
            Importer.slapScreenshot()
        }
    }
}

/// System-wide shortcuts via Carbon hot keys (no Accessibility permission needed).
enum HotKeys {
    private static var refs: [EventHotKeyRef] = []
    private static var installed = false

    static func registerAll() {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hotKey = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
                let index = Int(hotKey.id)
                if HotAction.allCases.indices.contains(index) {
                    DispatchQueue.main.async { MainActor.assumeIsolated { HotAction.allCases[index].perform() } }
                }
                return noErr
            }, 1, &spec, nil, nil)
        }
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        for (index, action) in HotAction.allCases.enumerated() {
            guard let shortcut = action.shortcut else { continue }
            var ref: EventHotKeyRef?
            RegisterEventHotKey(shortcut.key, shortcut.modifiers, EventHotKeyID(signature: 0x42_49_4E_54, id: UInt32(index)),
                                GetApplicationEventTarget(), 0, &ref)
            if let ref { refs.append(ref) }
        }
    }

    static func shortcut(from event: NSEvent) -> Shortcut? {
        let flags = event.modifierFlags
        var mods: UInt32 = 0
        var label = ""
        if flags.contains(.control) { mods |= UInt32(controlKey); label += "⌃" }
        if flags.contains(.option) { mods |= UInt32(optionKey); label += "⌥" }
        if flags.contains(.shift) { mods |= UInt32(shiftKey); label += "⇧" }
        if flags.contains(.command) { mods |= UInt32(cmdKey); label += "⌘" }
        // A global shortcut needs ⌘, ⌃ or ⌥ or it would swallow ordinary typing.
        guard mods & UInt32(cmdKey | controlKey | optionKey) != 0 else { return nil }
        let names: [Int: String] = [kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_LeftArrow: "←",
                                    kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓"]
        let key = names[Int(event.keyCode)] ?? event.charactersIgnoringModifiers?.uppercased() ?? "?"
        return Shortcut(key: UInt32(event.keyCode), modifiers: mods, label: label + key)
    }
}

// MARK: - Updates

enum Updater {
    static let repo = "genckazo/binterez"

    /// Asks GitHub for the newest release. Sends nothing about the user.
    static func check(silent: Bool) {
        guard let url = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else { return }
        Task { @MainActor in
            let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String,
                  let page = (json["html_url"] as? String).flatMap(URL.init) else {
                if !silent { alert("Couldn't check for updates", "GitHub didn't answer. Try again later.") }
                return
            }
            let latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
            if latest.compare(current, options: .numeric) == .orderedDescending {
                let box = NSAlert()
                box.messageText = "Binterez \(latest) is available"
                box.informativeText = "You have \(current). Download the new version from GitHub?"
                box.addButton(withTitle: "Download")
                box.addButton(withTitle: "Later")
                if box.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(page) }
            } else if !silent {
                alert("You're up to date", "Binterez \(current) is the newest version.")
            }
        }
    }

    @MainActor
    private static func alert(_ title: String, _ text: String) {
        let box = NSAlert()
        box.messageText = title
        box.informativeText = text
        box.runModal()
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var store: Store
    @AppStorage("slapSound") private var slapSound = true
    @AppStorage("menuBarIcon") private var menuBarIcon = true
    @AppStorage("dockIcon") private var dockIcon = true
    @AppStorage("autoUpdate") private var autoUpdate = true
    @AppStorage(StoreIngest.enabledKey) private var storePublishing = true
    @AppStorage(StoreIngest.autoSyncKey) private var storeAutoSync = false
    @AppStorage(StoreIngest.baseURLKey) private var storeBaseURL = StoreIngest.defaultBaseURL
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled

    var body: some View {
        TabView {
            Form {
                Toggle("Play a sound when something lands", isOn: $slapSound)
                Toggle("Show in the menu bar", isOn: $menuBarIcon)
                Toggle("Show in the Dock", isOn: $dockIcon)
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { on in
                        do {
                            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }
                Toggle("Check for updates automatically", isOn: $autoUpdate)
                Text("Binterez keeps running after you close the window, so slaps always land. With the Dock icon off it lives only in the menu bar.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .tabItem { Label("General", systemImage: "gearshape") }

            Form {
                ForEach(HotAction.allCases) { action in
                    LabeledContent(action.title) { ShortcutRecorder(action: action) }
                }
                Text("Click a shortcut, then press the new keys. Press Delete to turn one off. These work from any app.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .tabItem { Label("Shortcuts", systemImage: "keyboard") }

            Form {
                Picker("Keep boards", selection: Binding(
                    get: { location },
                    set: { choose($0) }
                )) {
                    Text("On this Mac").tag("local")
                    if Store.iCloudRoot != nil { Text("In iCloud Drive (syncs)").tag("icloud") }
                    Text("In another folder…").tag("custom")
                }
                .pickerStyle(.radioGroup)
                LabeledContent("Folder") {
                    Text(store.root.path).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([store.root]) }
                Text("To sync with another Mac or the iPhone app, choose iCloud Drive here, then pick the same “Binterez” folder on the other device. Your current boards are copied across; nothing is deleted from the old folder.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .tabItem { Label("Library", systemImage: "icloud") }

            Form {
                Toggle("Allow store publishing", isOn: $storePublishing)
                Toggle("Auto-sync new pins on all boards", isOn: $storeAutoSync)
                    .disabled(!storePublishing)
                TextField("Store base URL", text: $storeBaseURL)
                if StoreIngest.endpoint(for: storeBaseURL) == nil {
                    Text("Enter an HTTP or HTTPS base URL, without a query or fragment.")
                        .foregroundStyle(.red)
                }
                Text("Right-click a board to enable publishing just for that board. New pins on enabled boards or with auto-sync on send their images and details to this URL. Existing pins are not sent.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .formStyle(.grouped)
            .tabItem { Label("Store", systemImage: "storefront") }
        }
        .frame(width: 480, height: 330)
    }

    private var location: String {
        if store.root.standardizedFileURL == Store.localRoot.standardizedFileURL { return "local" }
        if store.root.standardizedFileURL == Store.iCloudRoot?.standardizedFileURL { return "icloud" }
        return "custom"
    }

    private func choose(_ tag: String) {
        switch tag {
        case "local": store.moveLibrary(to: nil)
        case "icloud": if let root = Store.iCloudRoot { store.moveLibrary(to: root) }
        default:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = true
            panel.prompt = "Use This Folder"
            if panel.runModal() == .OK, let url = panel.url { store.moveLibrary(to: url) }
        }
    }
}

struct ShortcutRecorder: View {
    let action: HotAction
    @State private var recording = false
    @State private var label = ""
    @State private var monitor: Any?

    var body: some View {
        Button(recording ? "Press keys…" : (label.isEmpty ? "Off" : label)) {
            recording ? stop() : start()
        }
        .frame(minWidth: 110)
        .onAppear { label = action.shortcut?.label ?? "" }
        .onDisappear { stop() }
    }

    private func start() {
        recording = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stop()
            } else if event.keyCode == UInt16(kVK_Delete) {
                action.shortcut = nil
                label = ""
                stop()
            } else if let shortcut = HotKeys.shortcut(from: event) {
                action.shortcut = shortcut
                label = shortcut.label
                stop()
            } else {
                NSSound.beep()
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
}

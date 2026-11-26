import Carbon.HIToolbox
import SwiftUI

@main
struct BinterezApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var store = Store.shared

    var body: some Scene {
        Window("Binterez", id: "main") {
            ContentView()
                .environmentObject(store)
                .frame(minWidth: 560, minHeight: 380)
        }
        .defaultSize(width: 1100, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Board") { store.addBoard() }
                    .keyboardShortcut("n")
            }
            CommandGroup(after: .toolbar) {
                Button("Zoom to Fit") { CanvasView.current?.fit() }
                    .keyboardShortcut("0")
                Button("Tidy Up") { store.tidy(); CanvasView.current?.fit() }
                    .keyboardShortcut("t")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let server = SlapServer()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        server.start()

        // ⌃⌥B: show or hide the board from anywhere.
        HotKey.register(key: kVK_ANSI_B, id: 1) {
            if NSApp.isActive {
                NSApp.hide(nil)
            } else {
                NSApp.activate(ignoringOtherApps: true)
                NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
            }
        }
        // ⌃⌥V: slap whatever image (or image link) is on the clipboard, without leaving the browser.
        HotKey.register(key: kVK_ANSI_V, id: 2) {
            Task { @MainActor in
                if !Importer.importPasteboard(.general) { NSSound.beep() }
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { Store.shared.saveNow() }
    }
}

/// System-wide shortcuts via Carbon hot keys (no Accessibility permission needed).
enum HotKey {
    private static var handlers: [UInt32: () -> Void] = [:]
    private static var installed = false

    static func register(key: Int, id: UInt32, handler: @escaping () -> Void) {
        handlers[id] = handler
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                var hotKey = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                  nil, MemoryLayout<EventHotKeyID>.size, nil, &hotKey)
                HotKey.handlers[hotKey.id]?()
                return noErr
            }, 1, &spec, nil, nil)
        }
        var ref: EventHotKeyRef?
        RegisterEventHotKey(UInt32(key), UInt32(controlKey | optionKey),
                            EventHotKeyID(signature: 0x42_49_4E_54, id: id), GetApplicationEventTarget(), 0, &ref)
    }
}

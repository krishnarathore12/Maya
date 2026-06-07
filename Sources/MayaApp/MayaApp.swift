import AppKit
import OSLog
import SwiftUI

@main
struct MayaApp: App {
    @NSApplicationDelegateAdaptor(AppShell.self) private var appShell

    var body: some Scene {
        Settings {
            SettingsView()
        }
    }
}

@MainActor
final class AppShell: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private static let logger = Logger(subsystem: "com.krishna.maya", category: "shell")
    private let appModel = AppModel()
    private var panel: NSPanel?
    private var statusItem: NSStatusItem?

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        Self.logger.notice("Application finished launching")
        if let icon = NSImage(named: "AppIcon") {
            NSApp.applicationIconImage = icon
        }
        configureStatusItem()
        configurePanel()
        DispatchQueue.main.async { [weak self] in
            self?.showPanel()
        }
    }

    private func configureStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "sparkles",
            accessibilityDescription: "Maya"
        )
        item.button?.target = self
        item.button?.action = #selector(togglePanel)
        statusItem = item
    }

    private func configurePanel() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 520),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )

        panel.title = "Maya"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.delegate = self
        panel.setFrameAutosaveName("MayaPanel")
        panel.center()
        panel.contentView = NSHostingView(rootView: RootView(model: appModel))

        self.panel = panel
    }

    @objc
    private func togglePanel() {
        guard let panel else { return }

        if panel.isVisible {
            panel.orderOut(nil)
        } else {
            showPanel()
        }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        if !flag {
            showPanel()
        }
        return true
    }

    private func showPanel() {
        Self.logger.notice("Showing Maya panel; exists: \(self.panel != nil)")
        panel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        Self.logger.notice(
            "Panel visible: \(self.panel?.isVisible ?? false), window: \(self.panel?.windowNumber ?? -1)"
        )
    }
}

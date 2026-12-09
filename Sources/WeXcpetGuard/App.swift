import AppKit
import Combine
import SwiftUI
import ThermalCore

@main
struct WeXcpetGuardApp {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let monitor = Monitor()
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private var window: NSWindow?
    private var subscriptions: [AnyCancellable] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        if let button = statusItem.button {
            button.target = self
            button.action = #selector(showWindow)
            button.image = StatusBarIcon.makeImage()
            button.imagePosition = .imageLeading
            button.imageScaling = .scaleNone
            button.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .medium)
        }
        updateMenu()
        monitor.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            self?.updateMenu()
        }.store(in: &subscriptions)
        monitor.start()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow()
        return false
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
    }

    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === window else { return }
        window = nil
    }

    private func updateMenu() {
        let temperature = monitor.latest?.temperature?.roundedLabel ?? "—"
        statusItem.button?.title = temperature
        statusItem.button?.setAccessibilityLabel("\(AppIdentity.displayName)，\(monitor.heat.label)，\(temperature)")
    }

    @objc private func showWindow() {
        monitor.refreshLoginStatus()
        if window == nil {
            let root = Dashboard(monitor: monitor, quit: { NSApp.terminate(nil) })
            let controller = NSHostingController(rootView: root)
            let dashboard = NSWindow(contentViewController: controller)
            dashboard.title = AppIdentity.displayName
            dashboard.titlebarAppearsTransparent = true
            dashboard.titleVisibility = .hidden
            dashboard.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            dashboard.isReleasedWhenClosed = false
            dashboard.delegate = self
            dashboard.minSize = NSSize(width: 600, height: 510)
            dashboard.setContentSize(NSSize(width: 690, height: 580))
            dashboard.center()
            window = dashboard
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}

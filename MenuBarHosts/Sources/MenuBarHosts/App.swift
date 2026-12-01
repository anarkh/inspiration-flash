import AppKit
import Darwin
import SwiftUI

@main
enum HostsApp {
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
    private let store = HostsStore()
    private let layout = PanelLayout()
    private var statusItem: NSStatusItem?
    private var panel: HostsPanel?
    private var outsideClickMonitor: Any?
    private var instanceLock: Int32 = -1

    func applicationDidFinishLaunching(_ notification: Notification) {
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                       appropriateFor: nil, create: true).appendingPathComponent("MenuBarHosts")
            try FileManager.default.createDirectory(at: support, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            instanceLock = Darwin.open(support.appendingPathComponent("instance.lock").path,
                                       O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK | O_NONBLOCK, mode_t(0o600))
            guard instanceLock >= 0 else {
                if errno == EWOULDBLOCK || errno == EAGAIN { NSApp.terminate(nil); return }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Hosts 无法启动"
            alert.informativeText = error.localizedDescription
            alert.runModal()
            NSApp.terminate(nil)
            return
        }

        EditingMenu.install(on: NSApp)
        store.reload()
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem = item
        if let button = item.button {
            button.image = AppArtwork.statusIcon
            button.setAccessibilityLabel("Hosts 域名映射")
            button.toolTip = "Hosts · 本机域名映射"
            button.target = self
            button.action = #selector(togglePanel)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        let controller = NSHostingController(rootView: HostsView(store: store, layout: layout))
        // The window owns sizing; SwiftUI scroll content must not enlarge it.
        controller.sizingOptions = []
        if #available(macOS 13.3, *) { controller.safeAreaRegions = [] }
        controller.preferredContentSize = layout.size
        controller.view.setFrameSize(layout.size)
        let panel = HostsPanel(controller: controller, size: layout.size)
        panel.delegate = self
        self.panel = panel
        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            self?.hidePanel()
        }
        NotificationCenter.default.addObserver(self, selector: #selector(applicationResignedActive(_:)),
                                               name: NSApplication.didResignActiveNotification, object: NSApp)
        NotificationCenter.default.addObserver(self, selector: #selector(screenParametersChanged(_:)),
                                               name: NSApplication.didChangeScreenParametersNotification, object: nil)
    }

    @objc private func togglePanel() {
        guard let button = statusItem?.button else { return }
        if NSApp.currentEvent?.type == .rightMouseUp {
            hidePanel()
            let menu = NSMenu()
            let show = menu.addItem(withTitle: "打开 Hosts", action: #selector(showPanel), keyEquivalent: "")
            show.target = self
            menu.addItem(.separator())
            let quit = menu.addItem(withTitle: "退出 Hosts", action: #selector(quit), keyEquivalent: "")
            quit.target = self
            quit.isEnabled = !store.isSaving
            menu.autoenablesItems = false
            statusItem?.menu = menu
            button.performClick(nil)
            statusItem?.menu = nil
        } else if panel?.isVisible == true {
            hidePanel()
        } else {
            showPanel()
        }
    }

    @objc private func showPanel() {
        guard let button = statusItem?.button, let panel, let frame = layout.fit(to: button) else { return }
        store.reload(clearMessage: false)
        panel.contentViewController?.preferredContentSize = frame.size
        panel.setFrame(frame, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
    }

    @objc private func hidePanel() { panel?.orderOut(nil) }

    @objc private func applicationResignedActive(_ notification: Notification) { hidePanel() }

    @objc private func screenParametersChanged(_ notification: Notification) {
        if panel?.isVisible == true { showPanel() }
    }

    func windowDidResignKey(_ notification: Notification) {
        hidePanel()
    }

    @objc private func quit() {
        if !store.isSaving { NSApp.terminate(nil) }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showPanel()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        store.isSaving ? .terminateCancel : .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        HostsAuthorization.shutdown()
        if let outsideClickMonitor { NSEvent.removeMonitor(outsideClickMonitor) }
        NotificationCenter.default.removeObserver(self)
        if instanceLock >= 0 { Darwin.close(instanceLock) }
    }
}

import AppKit

/// A menu-bar panel whose full frame is positioned by the app, including its top edge.
final class HostsPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    init(controller: NSViewController, size: NSSize) {
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        isReleasedWhenClosed = false
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary, .transient, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        contentViewController = controller
        contentView?.wantsLayer = true
        contentView?.layer?.cornerRadius = 14
        contentView?.layer?.masksToBounds = true
    }

    override func cancelOperation(_ sender: Any?) { orderOut(sender) }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        EditingMenu.perform(event, in: self) || super.performKeyEquivalent(with: event)
    }
}

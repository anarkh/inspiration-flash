import AppKit
import Combine

@MainActor
final class PanelLayout: ObservableObject {
    @Published private(set) var size = NSSize(width: 480, height: 600)

    /// AppKit screen coordinates throughout: origin at the bottom left, in points.
    /// Clamp the complete frame, rather than just sizing a system-positioned popover.
    nonisolated static func frame(visibleFrame: NSRect, anchor: NSRect) -> NSRect {
        let margin: CGFloat = 12
        let bounds = visibleFrame.insetBy(dx: min(margin, visibleFrame.width / 4),
                                         dy: min(margin, visibleFrame.height / 4))
        let size = NSSize(width: min(480, bounds.width), height: min(600, bounds.height))
        let x = min(max(anchor.midX - size.width / 2, bounds.minX), bounds.maxX - size.width)
        let y = min(max(anchor.minY - 8 - size.height, bounds.minY), bounds.maxY - size.height)
        return NSRect(origin: NSPoint(x: x, y: y), size: size)
    }

    func fit(to button: NSStatusBarButton) -> NSRect? {
        guard let window = button.window else { return nil }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        let center = NSPoint(x: anchor.midX, y: anchor.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(center) }) ?? window.screen ?? NSScreen.main else {
            return nil
        }
        let frame = Self.frame(visibleFrame: screen.visibleFrame, anchor: anchor)
        size = frame.size
        return frame
    }

    var mappingListHeight: CGFloat { min(220, max(100, size.height - 370)) }
}

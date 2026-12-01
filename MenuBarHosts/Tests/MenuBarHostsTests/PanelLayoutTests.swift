import AppKit
import SwiftUI
import XCTest
@testable import MenuBarHosts

final class PanelLayoutTests: XCTestCase {
    func testAllFourEdgesStayOnScreenForMenuBarAnchors() {
        let visible = NSRect(x: 0, y: 64, width: 1440, height: 790)
        for x in [CGFloat(0), 720, 1430] {
            let anchor = NSRect(x: x, y: 854, width: 24, height: 30)
            let frame = PanelLayout.frame(visibleFrame: visible, anchor: anchor)
            XCTAssertTrue(visible.contains(frame), "Full panel must fit, including its top: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxY, visible.maxY - 12)
            XCTAssertGreaterThanOrEqual(frame.minY, visible.minY + 12)
            XCTAssertGreaterThanOrEqual(frame.minX, visible.minX + 12)
            XCTAssertLessThanOrEqual(frame.maxX, visible.maxX - 12)
        }
    }

    func testShortDisplayShrinksWholeWindowBeforePositioning() {
        let visible = NSRect(x: 0, y: 48, width: 1024, height: 500)
        let frame = PanelLayout.frame(visibleFrame: visible, anchor: NSRect(x: 900, y: 548, width: 24, height: 24))
        XCTAssertTrue(visible.contains(frame))
        XCTAssertLessThan(frame.height, 600)
        XCTAssertEqual(frame.height, 476)
        XCTAssertEqual(frame.maxY, 536)
    }

    func testSecondaryDisplaysWithNegativeOrigins() {
        for visible in [NSRect(x: -1920, y: 50, width: 1920, height: 1000),
                        NSRect(x: 0, y: -900, width: 1280, height: 800),
                        NSRect(x: 1920, y: 1200, width: 1024, height: 700)] {
            let anchor = NSRect(x: visible.maxX - 40, y: visible.maxY, width: 24, height: 24)
            let frame = PanelLayout.frame(visibleFrame: visible, anchor: anchor)
            XCTAssertTrue(visible.contains(frame), "Must use this display's origin: \(frame)")
            XCTAssertLessThanOrEqual(frame.maxY, visible.maxY - 12)
        }
    }

    func testNarrowScreenAndDockLeaveEveryEdgeReachable() {
        let visible = NSRect(x: 80, y: 60, width: 440, height: 560)
        let frame = PanelLayout.frame(visibleFrame: visible, anchor: NSRect(x: 510, y: 620, width: 24, height: 24))
        XCTAssertTrue(visible.contains(frame))
        XCTAssertLessThan(frame.width, 480)
        XCTAssertLessThan(frame.height, 600)
    }

    func testStaleAnchorOutsideScreenCannotPlacePanelOffscreen() {
        let visible = NSRect(x: 0, y: 48, width: 1440, height: 800)
        for anchor in [NSRect(x: 3000, y: 3000, width: 24, height: 24),
                       NSRect(x: -2000, y: -2000, width: 24, height: 24)] {
            XCTAssertTrue(visible.contains(PanelLayout.frame(visibleFrame: visible, anchor: anchor)))
        }
    }

    @MainActor
    func testNativePanelFitsFullSwiftUIContentWithoutPopoverPlacement() throws {
        _ = NSApplication.shared
        guard let screen = NSScreen.main else { throw XCTSkip("WindowServer screen is unavailable") }
        let layout = PanelLayout()
        let controller = NSHostingController(rootView: HostsView(store: HostsStore(), layout: layout))
        controller.sizingOptions = []
        if #available(macOS 13.3, *) { controller.safeAreaRegions = [] }
        controller.preferredContentSize = layout.size
        controller.view.setFrameSize(layout.size)
        let panel = HostsPanel(controller: controller, size: layout.size)
        defer { panel.close() }
        let visible = screen.visibleFrame
        let anchor = NSRect(x: visible.maxX - 40, y: visible.maxY, width: 24, height: 24)
        let frame = PanelLayout.frame(visibleFrame: visible, anchor: anchor)
        panel.setFrame(frame, display: false)
        panel.contentView?.layoutSubtreeIfNeeded()

        XCTAssertTrue(visible.contains(panel.frame), "Native window must keep every edge visible")
        XCTAssertEqual(panel.frame, frame)
        XCTAssertEqual(try XCTUnwrap(panel.contentView).bounds.size, frame.size)
        XCTAssertTrue(panel.canBecomeKey, "Text inputs must accept keyboard focus")
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertFalse(panel.isVisible, "This test must not open a window on the desktop")
    }
}

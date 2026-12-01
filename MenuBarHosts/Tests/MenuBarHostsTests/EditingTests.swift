import AppKit
import XCTest
@testable import MenuBarHosts

/// Exercise native responder routing without reading or replacing the user's clipboard.
private final class TestClipboardEditor: NSTextView {
    let clipboard = NSPasteboard.withUniqueName()

    override func paste(_ sender: Any?) {
        if let text = clipboard.string(forType: .string) {
            insertText(text, replacementRange: selectedRange())
        }
    }

    override func copy(_ sender: Any?) {
        clipboard.clearContents()
        clipboard.setString((string as NSString).substring(with: selectedRange()), forType: .string)
    }

    override func cut(_ sender: Any?) {
        copy(sender)
        insertText("", replacementRange: selectedRange())
    }
}

@MainActor
final class EditingTests: XCTestCase {
    private func event(_ character: String, modifiers: NSEvent.ModifierFlags = .command) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                                      windowNumber: 0, context: nil, characters: character,
                                      charactersIgnoringModifiers: character, isARepeat: false, keyCode: 0))
    }

    func testPanelRoutesPasteSelectAllCopyAndCutToFocusedEditor() throws {
        _ = NSApplication.shared
        guard NSScreen.main != nil else { throw XCTSkip("WindowServer screen is unavailable") }
        let editor = TestClipboardEditor(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        defer { editor.clipboard.releaseGlobally() }
        editor.isRichText = false
        let controller = NSViewController()
        controller.view = editor
        let panel = HostsPanel(controller: controller, size: editor.frame.size)
        defer { panel.close() }
        XCTAssertTrue(panel.makeFirstResponder(editor))
        editor.clipboard.setString("dev.example.com", forType: .string)

        XCTAssertTrue(panel.performKeyEquivalent(with: try event("v")))
        XCTAssertEqual(editor.string, "dev.example.com")
        XCTAssertTrue(panel.performKeyEquivalent(with: try event("a")))
        XCTAssertEqual(editor.selectedRange().length, editor.string.utf16.count)
        XCTAssertTrue(panel.performKeyEquivalent(with: try event("c")))
        XCTAssertEqual(editor.clipboard.string(forType: .string), "dev.example.com")
        XCTAssertTrue(panel.performKeyEquivalent(with: try event("x")))
        XCTAssertEqual(editor.string, "")
        XCTAssertTrue(panel.performKeyEquivalent(with: try event("v")))
        XCTAssertEqual(editor.string, "dev.example.com")
        XCTAssertFalse(panel.isVisible)
    }

    func testEditingMenuProvidesSystemShortcuts() {
        let menu = EditingMenu.make()
        for key in ["v", "c", "x", "a"] {
            let item = menu.items.first { $0.keyEquivalent == key }
            XCTAssertEqual(item?.keyEquivalentModifierMask, .command)
            XCTAssertNil(item?.target)
            XCTAssertNotNil(item?.action)
        }
    }
}

import AppKit

@MainActor
enum EditingMenu {
    static func make() -> NSMenu {
        let menu = NSMenu(title: "编辑")
        for (title, action, key) in [
            ("撤销", Selector(("undo:")), "z"),
            ("重做", Selector(("redo:")), "Z"),
            ("剪切", #selector(NSText.cut(_:)), "x"),
            ("复制", #selector(NSText.copy(_:)), "c"),
            ("粘贴", #selector(NSText.paste(_:)), "v"),
            ("全选", #selector(NSText.selectAll(_:)), "a")
        ] {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key.lowercased())
            item.keyEquivalentModifierMask = key == "Z" ? [.command, .shift] : [.command]
            // A nil target sends the action through the responder chain to the focused field.
        }
        return menu
    }

    static func install(on application: NSApplication) {
        let mainMenu = NSMenu()
        let appItem = mainMenu.addItem(withTitle: "Hosts", action: nil, keyEquivalent: "")
        let appMenu = NSMenu(title: "Hosts")
        let quit = appMenu.addItem(withTitle: "退出 Hosts", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        quit.target = application
        appItem.submenu = appMenu
        let editItem = mainMenu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "")
        editItem.submenu = make()
        application.mainMenu = mainMenu
    }

    static func perform(_ event: NSEvent, in window: NSWindow) -> Bool {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        guard modifiers == [.command] || modifiers == [.command, .shift] else { return false }
        guard let key = event.charactersIgnoringModifiers?.lowercased() else { return false }
        let action: Selector
        switch (key, modifiers.contains(.shift)) {
        case ("v", false): action = #selector(NSText.paste(_:))
        case ("c", false): action = #selector(NSText.copy(_:))
        case ("x", false): action = #selector(NSText.cut(_:))
        case ("a", false): action = #selector(NSText.selectAll(_:))
        case ("z", false): action = Selector(("undo:"))
        case ("z", true): action = Selector(("redo:"))
        default: return false
        }
        // Nonactivating panels must route editing to their own focused field,
        // including when AppKit has not made them NSApplication.keyWindow.
        return window.firstResponder?.tryToPerform(action, with: window) == true ||
            NSApp.sendAction(action, to: nil, from: window)
    }
}

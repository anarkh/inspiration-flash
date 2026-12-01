import AppKit

@MainActor
enum AppArtwork {
    static let icon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "HostsIcon", withExtension: "icns") else { return nil }
        return NSImage(contentsOf: url)
    }()

    static let statusIcon: NSImage? = {
        let image = Bundle.main.url(forResource: "HostsStatusTemplate", withExtension: "pdf")
            .flatMap { NSImage(contentsOf: $0) } ?? NSImage(systemSymbolName: "network", accessibilityDescription: "Hosts 域名映射")
        image?.size = NSSize(width: 20, height: 18)
        image?.isTemplate = true
        return image
    }()
}
